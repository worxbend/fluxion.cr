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
      [Command.new(argv, timeout: TIMEOUT)]
    end
  end

  # `git-repo` — clone at an exact commit.
  #
  # The checkout is built in place: `git init` in the destination, then a fetch
  # and a detach onto the pinned commit. Nothing is staged elsewhere first, so a
  # run interrupted partway leaves a destination that already has a `.git` and
  # is therefore inspected rather than rebuilt on the next run — it keeps
  # failing the origin or HEAD check until someone removes the directory.
  class GitRepoExecutor < StepExecutor
    TIMEOUT = 10.minutes

    def supports?(step : Step) : Bool
      step.is_a?(GitRepoStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      repo = step.as(GitRepoStep).repos.find { |candidate| candidate.destination == item.key }
      return [] of Command unless repo

      destination = expand(repo.destination)
      depth = repo.depth.try { |value| ["--depth", value.to_s] } || [] of String

      commands = [
        Command.new(["git", "init", "--quiet", "--", destination], timeout: TIMEOUT),
        Command.new(["git", "-C", destination, "remote", "add", "origin", repo.url], timeout: TIMEOUT),
        # Fetching the commit directly keeps the pin reachable even after the
        # upstream default branch has moved past a shallow depth.
        Command.new(["git", "-c", "protocol.file.allow=never", "-C", destination, "fetch"] +
                    depth + ["origin", repo.ref], timeout: TIMEOUT),
        Command.new(["git", "-C", destination, "checkout", "--detach", "FETCH_HEAD"], timeout: TIMEOUT),
      ]

      if repo.submodules?
        commands << Command.new(
          ["git", "-c", "protocol.allow=never", "-c", "protocol.https.allow=always",
           "-C", destination, "submodule", "update", "--init", "--recursive"], timeout: TIMEOUT)
      end

      commands
    end

    # An existing destination is inspected, never pulled or reset: overwriting
    # a checkout the user has been working in would lose their work.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      repo = step.as(GitRepoStep).repos.find { |candidate| candidate.destination == item.key }
      return StepResult::Success.new(item.key) unless repo

      destination = expand(repo.destination)
      return run_commands(step, item, runner) { |line| sink.call(line) } unless Dir.exists?(destination)

      unless Dir.exists?(File.join(destination, ".git"))
        return StepResult::Failure.new(item.key,
          "git-repo destination exists but is not a Git worktree: #{destination}", 1)
      end

      verify(repo, destination, item, runner)
    end

    private def verify(repo : GitRepo, destination : String, item : StepItem, runner : ShellRunner) : StepResult
      env = {"GIT_OPTIONAL_LOCKS" => "0"}

      origin = runner.run(Command.new(["git", "-C", destination, "remote", "get-url", "origin"],
        env: env, timeout: TIMEOUT))
      unless origin.success? && origin.stdout.strip == repo.url
        return StepResult::Failure.new(item.key,
          "git-repo destination origin does not match the configured URL", 1)
      end

      head = runner.run(Command.new(["git", "-C", destination, "rev-parse", "--verify", "HEAD"],
        env: env, timeout: TIMEOUT))
      unless head.success? && head.stdout.strip.compare(repo.ref, case_insensitive: true) == 0
        return StepResult::Failure.new(item.key,
          "git-repo destination HEAD does not match the configured commit", 1)
      end

      StepResult::Success.new(item.key, detected_version: repo.ref[0, 7])
    end

    private def expand(path : String) : String
      # Destinations support shell-style paths so they can be copied straight
      # out of an existing script.
      expanded = path.gsub(/\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}/) do |_, match|
        ENV[match[1]]?.presence || match[2]? || ""
      end
      expanded.starts_with?("~/") ? File.join(Host.home, expanded[2..]) : expanded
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
