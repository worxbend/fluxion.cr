require "file_utils"

module Fluxion::Executor
  # Executors that change system or account state: group membership, git
  # configuration, checked-out repositories, systemd units, and sysctl-style
  # settings.
  # `user-groups` — append-only membership.
  class UserGroupsExecutor < StepExecutor
    TIMEOUT = 30.seconds

    def supports?(step : Step) : Bool
      step.is_a?(UserGroupsStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      groups = step.as(UserGroupsStep)
      _, group = UserGroupsStep.split_item_key(item.key)
      user = Host.require_target_user(groups.user)

      commands = [] of Command
      commands << Command.new(["sudo", "groupadd", "-f", group], timeout: TIMEOUT) if groups.create_missing?
      commands << Command.new(["sudo", "usermod", "-aG", group, user], timeout: TIMEOUT)
      commands
    end

    # A missing group usually means a typo or an uninstalled package, and
    # quietly creating a real but useless group would hide that.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      groups = step.as(UserGroupsStep)
      unless groups.create_missing?
        _, group = UserGroupsStep.split_item_key(item.key)

        exists = runner.run(Command.new(["getent", "group", group], timeout: TIMEOUT))
        unless exists.success?
          return StepResult::Failure.new(item.key,
            "group '#{group}' does not exist; install the package that provides it " \
            "or set createMissing: true", 1)
        end
      end
      run_commands(step, item, runner) { |line| sink.call(line) }
    end
  end

  # `git-config` — set one key at a time so drift is reportable per key.
  class GitConfigExecutor < StepExecutor
    TIMEOUT = 30.seconds

    def supports?(step : Step) : Bool
      step.is_a?(GitConfigStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      config = step.as(GitConfigStep)
      _, _, key = item.key.partition(':')
      value = config.entries[key]?
      return [] of Command unless value

      argv = ["git", "config", config.scope.flag, key, value]
      argv.unshift("sudo") if config.scope.privileged?
      [Command.new(argv, working_dir: GitScope.working_dir(config.scope), timeout: TIMEOUT)]
    end
  end

  # Where a `git config` for a scope is run from.
  module GitScope
    # `--global` and `--system` are about no repository at all, but git still
    # looks for one from the current directory first, and dies if what it
    # finds is broken: run from inside a worktree whose `.git` file points at
    # a path that is not there (a bind-mounted checkout, a removed worktree)
    # every key failed with "gitfile does not point to a valid repository".
    # `/` is in no repository. `--local` is about the one Fluxion was run in,
    # so it keeps the directory it has.
    def self.working_dir(scope : GitConfigScope) : String?
      scope.local? ? nil : "/"
    end
  end

  # Where a `git-repo` destination is on this machine.
  module GitDestination
    # Destinations support `~` and shell-style `${VAR:-default}` so they can
    # be copied straight out of an existing script. One implementation, used
    # by the executor and the probe alike: when the probe expanded only `~`,
    # `status` looked for a `${VAR}` destination under its literal name and
    # called a checkout that was there missing.
    def self.expand(path : String) : String
      expanded = path.gsub(/\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}/) do |_, match|
        ENV[match[1]]?.presence || match[2]? || ""
      end
      return Host.home if expanded == "~"
      expanded.starts_with?("~/") ? Path.posix(Host.home, expanded[2..]).normalize.to_s : expanded
    end

    # `https://host/a/b` and `https://host/a/b.git` are one repository.
    def self.same_remote?(left : String, right : String) : Bool
      normalize(left) == normalize(right)
    end

    private def self.normalize(url : String) : String
      url.strip.rchop('/').rchop(".git")
    end
  end

  # `git-repo` — a checkout of one exact commit.
  #
  # Declarative in both directions: a destination that is missing is cloned,
  # and one that is a clean checkout of the same repository at another commit
  # is moved to the pinned one. That second half is what makes bumping `ref`
  # in a profile work, and what lets the kind adopt a checkout made by hand
  # or by an older script instead of failing until someone deletes it.
  #
  # A new clone is built in a staging directory beside the destination and
  # renamed into place once it is whole. Built in place, a fetch cut short by
  # Ctrl-C or a dropped connection left a destination with a `.git` and no
  # commit, which every later run then inspected, found wanting, and refused.
  #
  # What is never done: writing into a directory that holds something else,
  # moving a checkout with uncommitted changes, or repointing a clone of a
  # different repository. Each is refused with what is there and what to do.
  class GitRepoExecutor < StepExecutor
    TIMEOUT = 10.minutes

    # Reads of an existing checkout must not take its index lock: the user
    # may have an editor or a `git status` prompt racing this.
    READ_ENV = {"GIT_OPTIONAL_LOCKS" => "0"}

    def supports?(step : Step) : Bool
      step.is_a?(GitRepoStep)
    end

    # The commands of a fresh clone, as if run on the destination itself —
    # the staging directory is an implementation detail a preview would only
    # be noisier for.
    def commands(step : Step, item : StepItem) : Array(Command)
      repo = find(step, item)
      return [] of Command unless repo

      destination = GitDestination.expand(repo.destination)
      [
        Command.new(["git", "init", "--quiet", "--", destination], timeout: TIMEOUT),
        Command.new(["git", "-C", destination, "remote", "add", "origin", repo.url], timeout: TIMEOUT),
      ] + checkout_commands(repo, destination)
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      repo = find(step, item)
      return StepResult::Success.new(item.key) unless repo

      destination = GitDestination.expand(repo.destination)
      started = Time.instant
      result = if Dir.exists?(File.join(destination, ".git"))
                 converge(repo, destination, item, runner) { |line| sink.call(line) }
               elsif occupied?(destination)
                 refuse(item, "#{destination} exists and is not a git repository; " \
                              "move it out of the way or choose another dest")
               else
                 clone(repo, destination, item, runner) { |line| sink.call(line) }
               end
      timed(result, Time.instant - started)
    rescue error : File::Error
      failure(item, error)
    end

    # --- a new clone ----------------------------------------------------------

    private def clone(repo : GitRepo, destination : String, item : StepItem, runner : ShellRunner,
                      &sink : String ->) : StepResult
      Dir.mkdir_p(File.dirname(destination))
      staging = "#{destination}.fluxion-#{Random::Secure.hex(8)}"
      sequence = [
        Command.new(["git", "init", "--quiet", "--", staging], timeout: TIMEOUT),
        Command.new(["git", "-C", staging, "remote", "add", "origin", repo.url], timeout: TIMEOUT),
      ] + checkout_commands(repo, staging)

      failed = run_sequence(item, sequence, runner) { |line| sink.call(line) }
      if failed
        FileUtils.rm_rf(staging)
        return failed
      end

      # An empty directory someone made ahead of time is in the way of the
      # rename and holds nothing to lose.
      Dir.delete(destination) if Dir.exists?(destination)
      File.rename(staging, destination)
      StepResult::Success.new(item.key, detected_version: short(repo.ref))
    rescue error : File::Error
      staging.try { |path| FileUtils.rm_rf(path) }
      raise error
    end

    # --- an existing checkout ---------------------------------------------------

    private def converge(repo : GitRepo, destination : String, item : StepItem, runner : ShellRunner,
                         &sink : String ->) : StepResult
      head = read(runner, destination, ["rev-parse", "--verify", "--quiet", "HEAD"])
      born = head.success?
      origin = read(runner, destination, ["remote", "get-url", "origin"])

      if origin.success?
        actual = origin.stdout.strip
        unless GitDestination.same_remote?(actual, repo.url)
          return refuse(item, "#{destination} is a clone of something else: its origin is #{actual}, " \
                              "and the profile says #{repo.url}; move it away or fix the profile")
        end
      elsif born
        return refuse(item, "#{destination} is a git repository with no origin remote; " \
                            "Fluxion will not point someone else's repository at #{repo.url}")
      end

      return StepResult::Success.new(item.key, detected_version: short(repo.ref)) if born && at?(head, repo)

      if born && dirty?(runner, destination)
        return refuse(item, "#{destination} has uncommitted changes and is at #{short(head.stdout.strip)}, " \
                            "not #{short(repo.ref)}; commit or stash them, then apply again")
      end

      move(repo, destination, item, runner, add_origin: !origin.success?) { |line| sink.call(line) }
    end

    # Fetch the pin and detach onto it. Branches are left where they are, so
    # commits the user made on one are still reachable from it afterwards. A
    # repository with no commit yet — a clone that was interrupted — goes
    # through the same two commands and comes out whole.
    private def move(repo : GitRepo, destination : String, item : StepItem, runner : ShellRunner,
                     add_origin : Bool, &sink : String ->) : StepResult
      sequence = checkout_commands(repo, destination)
      if add_origin
        sequence.unshift(Command.new(["git", "-C", destination, "remote", "add", "origin", repo.url], timeout: TIMEOUT))
      end

      run_sequence(item, sequence, runner) { |line| sink.call(line) } ||
        StepResult::Success.new(item.key, detected_version: short(repo.ref))
    end

    private def checkout_commands(repo : GitRepo, directory : String) : Array(Command)
      depth = repo.depth.try { |value| ["--depth", value.to_s] } || [] of String
      commands = [
        # Fetching the commit directly keeps the pin reachable even after the
        # upstream default branch has moved past a shallow depth.
        Command.new(["git", "-c", "protocol.file.allow=never", "-C", directory, "fetch"] +
                    depth + ["origin", repo.ref], timeout: TIMEOUT),
        Command.new(["git", "-C", directory, "checkout", "--detach", "FETCH_HEAD"], timeout: TIMEOUT),
      ]
      if repo.submodules?
        commands << Command.new(
          ["git", "-c", "protocol.allow=never", "-c", "protocol.https.allow=always",
           "-C", directory, "submodule", "update", "--init", "--recursive"], timeout: TIMEOUT)
      end
      commands
    end

    # --- helpers ----------------------------------------------------------------

    private def at?(head : ProcessResult, repo : GitRepo) : Bool
      head.stdout.strip.compare(repo.ref, case_insensitive: true) == 0
    end

    # Tracked files only. Untracked ones are not in the way of a checkout
    # unless the new commit has a file of the same name, and then git itself
    # refuses and says which.
    private def dirty?(runner : ShellRunner, destination : String) : Bool
      status = read(runner, destination, ["status", "--porcelain", "--untracked-files=no"])
      !status.success? || !status.stdout.strip.empty?
    end

    # A missing path and an empty directory are both free to clone into.
    private def occupied?(destination : String) : Bool
      return false unless File.exists?(destination) || File.symlink?(destination)
      !(Dir.exists?(destination) && Dir.empty?(destination))
    end

    private def read(runner : ShellRunner, destination : String, arguments : Array(String)) : ProcessResult
      runner.run(Command.new(["git", "-C", destination] + arguments, env: READ_ENV, timeout: TIMEOUT))
    end

    # The first command that fails, as a Failure; nil when all of them ran.
    private def run_sequence(item : StepItem, sequence : Array(Command), runner : ShellRunner,
                             &sink : String ->) : StepResult::Failure?
      sequence.each do |command|
        result = runner.run(command) { |line| sink.call(line) }
        next if command.success?(result.exit_code)

        return StepResult::Failure.new(item.key,
          "#{command.preview.join(' ')} exited #{result.exit_code}: #{result.detail}", result.exit_code)
      end
      nil
    end

    private def refuse(item : StepItem, message : String) : StepResult
      StepResult::Failure.new(item.key, message, 1)
    end

    private def timed(result : StepResult, elapsed : Time::Span) : StepResult
      case result
      when StepResult::Success then StepResult::Success.new(result.item, elapsed, result.detected_version)
      when StepResult::Failure then StepResult::Failure.new(result.item, result.error_message, result.exit_code, elapsed)
      else                          result
      end
    end

    private def short(commit : String) : String
      commit[0, 7]
    end

    private def find(step : Step, item : StepItem) : GitRepo?
      step.as(GitRepoStep).repos.find { |candidate| candidate.destination == item.key }
    end
  end

  # `systemd-unit` — enable or disable, start or stop, mask or unmask.
  #
  # A unit's declaration has two halves. What happens at boot — enabled,
  # disabled, masked — is symlinks, and `systemctl` arranges those with or
  # without a running manager. Whether it is running now is a question only a
  # manager can act on. Where there is none, the first half is still done and
  # the second is reported as skipped, with the reason, instead of failing the
  # phase with systemctl's own "System has not been booted with systemd".
  class SystemdUnitExecutor < StepExecutor
    TIMEOUT = 2.minutes

    def supports?(step : Step) : Bool
      step.is_a?(SystemdUnitStep)
    end

    # The whole declaration, which is what a preview should show.
    def commands(step : Step, item : StepItem) : Array(Command)
      units = step.as(SystemdUnitStep)
      unit = find(units, item)
      return [] of Command unless unit

      boot_commands(units, unit) + runtime_commands(units, unit)
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      # No systemctl at all — a non-systemd distribution — is nothing to fail
      # a workstation profile over either.
      unless runner.command_exists?("systemctl")
        return StepResult::Skipped.new(item.key, "systemctl is not available")
      end

      units = step.as(SystemdUnitStep)
      unit = find(units, item)
      return StepResult::Success.new(item.key) unless unit
      return run_commands(step, item, runner) { |line| sink.call(line) } if SystemdManager.running?(units.scope)

      apply_offline(units, unit, item, runner) { |line| sink.call(line) }
    end

    private def apply_offline(units : SystemdUnitStep, unit : SystemdUnit, item : StepItem,
                              runner : ShellRunner, &sink : String ->) : StepResult
      result = run_sequence(item, boot_commands(units, unit), runner) { |line| sink.call(line) }
      return result if unit.state.unchanged? || !result.is_a?(StepResult::Success)

      # Skipped rather than ok: the unit is not in the state the profile asks
      # for, and "ok" on the line would say it is.
      StepResult::Skipped.new(item.key,
        "#{boot_word(unit)}, but not #{unit.state}: #{SystemdManager.absence(units.scope)}")
    end

    private def boot_commands(units : SystemdUnitStep, unit : SystemdUnit) : Array(Command)
      name = unit.qualified_name
      # Masking is a refusal to start, so it replaces enablement rather than
      # combining with it.
      return [systemctl(units, "mask", name)] if unit.masked?

      commands = [] of Command
      # Only when the profile says `masked: false`. Lifting a mask an admin
      # put there because the profile merely enables the unit would be
      # deciding for them; then `enable` fails and says the unit is masked.
      commands << systemctl(units, "unmask", name) if unit.unmask?
      # `enabled: false` is a state to reach, not an instruction to skip: a
      # unit left enabled would start again at the next boot.
      commands << systemctl(units, unit.enabled? ? "enable" : "disable", name)
      commands
    end

    private def runtime_commands(units : SystemdUnitStep, unit : SystemdUnit) : Array(Command)
      name = unit.qualified_name
      case unit.state
      in .started?   then [systemctl(units, "start", name)]
      in .stopped?   then [systemctl(units, "stop", name)]
      in .unchanged? then [] of Command
      end
    end

    private def boot_word(unit : SystemdUnit) : String
      return "masked" if unit.masked?
      unit.enabled? ? "enabled" : "disabled"
    end

    private def run_sequence(item : StepItem, sequence : Array(Command), runner : ShellRunner,
                             &sink : String ->) : StepResult
      started = Time.instant
      sequence.each do |command|
        result = runner.run(command) { |line| sink.call(line) }
        next if command.success?(result.exit_code)

        return StepResult::Failure.new(item.key,
          "#{command.preview.join(' ')} exited #{result.exit_code}: #{result.detail}",
          result.exit_code, Time.instant - started)
      end
      StepResult::Success.new(item.key, Time.instant - started)
    end

    private def find(units : SystemdUnitStep, item : StepItem) : SystemdUnit?
      units.units.find { |candidate| candidate.qualified_name == item.key }
    end

    private def systemctl(step : SystemdUnitStep, verb : String, unit : String) : Command
      # The scope goes last. Anything shown to the user passes through the
      # redactor, which reads `--user <word>` as curl's credential flag: with
      # the flag first, a dry run printed `systemctl --user <redacted> unit`
      # and hid the one word that says what would happen.
      argv = ["systemctl", verb, unit, step.scope.flag]
      return Command.new(["sudo"] + argv, timeout: TIMEOUT) if step.scope.privileged?

      Command.new(argv, env: SystemdManager.user_environment, timeout: TIMEOUT)
    end
  end

  # `system-setting` — timedatectl / hostnamectl / localectl.
  class SystemSettingExecutor < StepExecutor
    TIMEOUT = 60.seconds

    def supports?(step : Step) : Bool
      step.is_a?(SystemSettingStep)
    end

    # All three tools are D-Bus clients of services systemd starts on demand,
    # so with no manager there is nobody to ask. Skipped, not failed: the
    # same profile has to stay usable in a container or an image build.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      unless SystemdManager.running?(SystemdScope::System)
        return StepResult::Skipped.new(item.key,
          "#{SystemdManager.absence(SystemdScope::System)}, so #{item.key} cannot be set")
      end
      run_commands(step, item, runner) { |line| sink.call(line) }
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      setting = step.as(SystemSettingStep)

      argv = case item.key
             when "localRtc"
               setting.local_rtc?.try { |value| ["sudo", "timedatectl", "set-local-rtc", value ? "1" : "0"] }
             when "ntp"
               setting.ntp?.try { |value| ["sudo", "timedatectl", "set-ntp", value.to_s] }
             when "timezone"
               setting.timezone.try { |value| ["sudo", "timedatectl", "set-timezone", value] }
             when "hostname"
               setting.hostname.try { |value| ["sudo", "hostnamectl", "set-hostname", value] }
             else
               locale_argv(setting, item.key)
             end

      argv ? [Command.new(argv, timeout: TIMEOUT)] : [] of Command
    end

    private def locale_argv(setting : SystemSettingStep, key : String) : Array(String)?
      return unless key.starts_with?("locale:")
      name = key.lchop("locale:")
      value = setting.locale[name]?
      value.try { |entry| ["sudo", "localectl", "set-locale", "#{name}=#{entry}"] }
    end
  end
end
