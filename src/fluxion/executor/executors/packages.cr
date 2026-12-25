module Fluxion::Executor
  # `packages` — every package that needs installing in one process, and one
  # process per package when that fails.
  #
  # The batch is the fast path: a manager's fixed cost per transaction is paid
  # once instead of once per package, which on Ubuntu is the difference between
  # minutes and an hour. The per-package fallback is the safe one: if `git`
  # installs and `some-typo` does not, the user still gets git and one clear
  # error rather than a transaction that rolled everything back.
  class PackagesExecutor < StepExecutor
    # What pacman prints when a mirror no longer has a file the sync database
    # names: the database on disk is older than the mirror.
    STALE_SYNC_MESSAGES = ["failed retrieving file", "failed to retrieve some files"]

    STALE_SYNC_NOTICE = "the pacman sync databases are older than the mirrors; " \
                        "refreshing, upgrading and installing in one transaction (pacman -Syu)"

    def supports?(step : Step) : Bool
      step.is_a?(PackagesStep)
    end

    # Pre-install actions run before the packages, and are tracked as their own
    # items so a failed metadata refresh is visible rather than folded into the
    # first package's failure.
    def items(step : Step) : Array(StepItem)
      packages = step.as(PackagesStep)
      actions = packages.actions.map_with_index do |action, index|
        StepItem.new(step.name, "action[#{index}]", ItemType::PackageAction,
          action.to_s, packages.package_manager, step)
      end
      actions + super
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      packages = step.as(PackagesStep)
      manager = packages.package_manager

      if item.item_type.package_action?
        index = item.key.lchop("action[").rchop("]").to_i?
        action = index.try { |value| packages.actions[value]? }
        return [] of Command unless action

        argv, success = manager.action_argv(action)
        return [Command.new(argv, timeout: packages.action_timeout, success_codes: success)]
      end

      [Command.new(manager.install_argv(item.key), timeout: packages.install_timeout)]
    end

    # One package on its own: the path a list of one takes, and the one every
    # package takes after a batch failed.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      if failure = missing_helper(step, item, runner)
        return failure
      end

      started = Time.instant
      command = commands(step, item).first?
      return StepResult::Success.new(item.key) unless command

      result = runner.run(command) { |line| sink.call(line) }
      if !command.success?(result.exit_code) && (recovery = stale_sync_recovery(step, [item], result))
        sink.call(recovery.reason)
        command = recovery.command
        result = runner.run(command) { |line| sink.call(line) }
      end
      return StepResult::Success.new(item.key, Time.instant - started) if command.success?(result.exit_code)

      StepResult::Failure.new(item.key, failure_message(command, result), result.exit_code, Time.instant - started)
    end

    # An AUR helper is not part of the distribution, so the step that needs it
    # can run on a machine that does not have it yet. Left to the process
    # launcher that read as "Failed to start process" with exit 127, once for
    # the batch and once more per package, and said nothing about the fix.
    private def missing_helper(step : Step, item : StepItem, runner : ShellRunner) : StepResult::Failure?
      manager = step.as(PackagesStep).package_manager
      return if !manager.aur? || runner.command_exists?(manager.command)

      StepResult::Failure.new(item.key,
        "#{manager.command} is not on PATH; add a step of kind aur-helper " \
        "(spec.helper: #{manager.command}) before this one", MissingCommand::EXIT_CODE)
    end

    # Packages batch; pre-install actions never do, since they have to finish
    # before any package is installed and each is its own tracked item.
    def batches?(step : Step, item : StepItem) : Bool
      item.item_type.package? && step.as(PackagesStep).package_manager.batches?
    end

    def batch_command(step : Step, items : Array(StepItem)) : Command?
      packages = step.as(PackagesStep)
      manager = packages.package_manager
      return unless manager.batches?

      Command.new(manager.install_argv(items.map(&.key)), timeout: packages.batch_timeout(items.size))
    end

    def batch_recovery(step : Step, items : Array(StepItem), result : ProcessResult) : Recovery?
      stale_sync_recovery(step, items, result)
    end

    # The command to run instead when pacman could not fetch what its sync
    # databases name, or nil for any other failure.
    #
    # A workstation's databases go stale within days: the mirrors replace
    # package files as new versions land, and `pacman -S` then asks for files
    # that are gone. Installing one package at a time only repeats the 404
    # once per package. Refreshing the databases and nothing else would let
    # the install succeed, against a system older than the databases — the
    # partial upgrade pacman does not support. The one supported answer is to
    # refresh, upgrade and install together, so that is the retry.
    #
    # Only pacman itself: an AUR helper's sync is its own business.
    private def stale_sync_recovery(step : Step, items : Array(StepItem), result : ProcessResult) : Recovery?
      packages = step.as(PackagesStep)
      return unless packages.package_manager.pacman? && items.all?(&.item_type.package?)

      output = result.stdout.downcase
      return unless STALE_SYNC_MESSAGES.any? { |message| output.includes?(message) }

      argv = packages.package_manager.sync_install_argv(items.map(&.key))
      Recovery.new(Command.new(argv, timeout: packages.action_timeout), STALE_SYNC_NOTICE)
    end
  end

  # The exit code a shell uses for a command it could not find, reused for a
  # step that is refused because its tool is not installed.
  module MissingCommand
    EXIT_CODE = 127
  end

  # `flatpak` — install applications from a remote.
  class FlatpakExecutor < StepExecutor
    def supports?(step : Step) : Bool
      step.is_a?(FlatpakStep)
    end

    # `-y` answers flatpak's questions; `--noninteractive` also stops it
    # drawing a progress table with cursor movement, which is noise in a log
    # and in the TUI's output pane.
    def commands(step : Step, item : StepItem) : Array(Command)
      flatpak = step.as(FlatpakStep)
      argv = flatpak.scope.mutating_argv(
        ["install", flatpak.scope.flag, "--noninteractive", "-y", flatpak.remote, item.key])
      [Command.new(argv, timeout: flatpak.timeout)]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      return FlatpakCommand.missing(item) unless runner.command_exists?(FlatpakCommand::NAME)
      run_commands(step, item, runner) { |line| sink.call(line) }
    end
  end

  # What the two flatpak kinds say when flatpak itself is not installed, which
  # on Arch it is not until the profile installs it.
  module FlatpakCommand
    NAME = "flatpak"

    def self.missing(item : StepItem) : StepResult::Failure
      StepResult::Failure.new(item.key,
        "flatpak is not on PATH; install it in an earlier step " \
        "(for example kind: pacman-packages, packages: [flatpak])", MissingCommand::EXIT_CODE)
    end
  end

  # `tool-packages` — ecosystem installers.
  class ToolPackagesExecutor < StepExecutor
    INSTALL_TIMEOUT = 30.minutes

    def supports?(step : Step) : Bool
      step.is_a?(ToolPackagesStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      tool = step.as(ToolPackagesStep)
      package = tool.packages.find { |candidate| candidate.name == item.key }
      return [] of Command unless package
      [Command.new(tool.backend.install_argv(package), timeout: INSTALL_TIMEOUT)]
    end

    # Checked up front so a missing backend produces an actionable message
    # instead of a bare command-not-found from each package in turn. The
    # runner looks where an earlier step of this run would have put it —
    # `~/.cargo/bin` after rustup, `~/.local/bin` after uv — not only on the
    # PATH Fluxion was started with.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      backend = step.as(ToolPackagesStep).backend
      unless runner.command_exists?(backend.command)
        return StepResult::Failure.new(item.key,
          "#{backend.command} is not installed: nothing on PATH or in the per-user tool directories " \
          "provides it; install it in an earlier step", 1)
      end
      run_commands(step, item, runner) { |line| sink.call(line) }
    end
  end

  # `sdkman-packages` — SDKMAN has no argv interface, only shell functions, so
  # its candidates are installed through a shell that has sourced it.
  class SdkmanExecutor < StepExecutor
    INSTALL_TIMEOUT = 20.minutes

    # `sdkman_auto_answer`: installing a second version of a candidate asks
    # whether to make it the default, and with stdin closed the question is
    # answered by end-of-file. Set after the init script, which loads the
    # user's config over anything set before it.
    #
    # Not a login shell (`-l`): the init script is sourced by name, and a
    # login shell would first run the user's profile, which commonly sources
    # SDKMAN itself and has been seen to fail in ways that have nothing to do
    # with the candidate.
    INSTALL_SCRIPT = <<-BASH
      init="${SDKMAN_DIR:-$HOME/.sdkman}/bin/sdkman-init.sh"
      if [ ! -s "$init" ]; then
        echo "SDKMAN is not installed: $init is missing; install it in an earlier step (toolchain kind SDKMAN)" >&2
        exit 127
      fi
      set +u
      source "$init"
      sdkman_auto_answer=true
      sdk install "$@"
      BASH

    def supports?(step : Step) : Bool
      step.is_a?(SdkmanPackagesStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      sdkman = step.as(SdkmanPackagesStep)
      candidate = sdkman.candidates.find { |value| value.candidate == item.key }
      return [] of Command unless candidate

      # Candidate and version travel as arguments, not as text spliced into
      # the script, so neither can be read as shell.
      argv = ["/bin/bash", "-c", INSTALL_SCRIPT, "sdk-install", candidate.candidate]
      candidate.version.try { |version| argv << version }
      [Command.new(argv, timeout: INSTALL_TIMEOUT)]
    end
  end

  # `system-update` — refresh metadata, or upgrade everything.
  class SystemUpdateExecutor < StepExecutor
    # The packages that carry the keys an Arch-family distribution signs its
    # packages with. Whichever of them the host has installed is brought up to
    # date before anything else is upgraded.
    PACMAN_KEYRINGS = %w[
      archlinux-keyring cachyos-keyring chaotic-keyring endeavouros-keyring
      manjaro-keyring garuda-keyring artix-keyring archlinuxarm-keyring
    ]

    # Stands in for the host's keyring packages in a preview, which must not
    # ask the host anything.
    KEYRING_PLACEHOLDER = "<installed keyring packages>"

    QUERY_TIMEOUT = 30.seconds

    def supports?(step : Step) : Bool
      step.is_a?(SystemUpdateStep)
    end

    # pacman is the one manager whose upgrade depends on the host: which
    # keyring packages to refresh first is only known by asking it.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      update = step.as(SystemUpdateStep)
      manager = update.package_manager
      return run_commands(step, item, runner) { |line| sink.call(line) } unless manager.pacman? || manager.aur?

      run_sequence(item, pacman_commands(update, installed_keyrings(runner)), runner) { |line| sink.call(line) }
    end

    # Keyrings first, then everything else.
    #
    # On a system that has not been upgraded for a while, the new packages are
    # signed with keys the installed keyring does not hold yet, and a plain
    # `pacman -Syu` stops at "signature is unknown trust" before it gets to the
    # keyring package that would have fixed it. Upgrading the keyring alone
    # first is the documented way round, and the one case where `-Sy` without
    # `-u` is right: the upgrade follows in the next command.
    private def pacman_commands(update : SystemUpdateStep, keyrings : Array(String)) : Array(Command)
      return [Command.new(PackageActionTable::PACMAN_SYU, timeout: update.timeout)] if keyrings.empty?

      [
        Command.new(["sudo", "pacman", "-Sy", "--needed", "--noconfirm"] + keyrings, timeout: update.timeout),
        Command.new(["sudo", "pacman", "-Su", "--noconfirm"], timeout: update.timeout),
      ]
    end

    # `pacman -Qq` prints the names it knows and complains about the rest on
    # the same stream, so only lines that are one of the names asked for count.
    private def installed_keyrings(runner : ShellRunner) : Array(String)
      result = runner.run(Command.new(["pacman", "-Qq"] + PACMAN_KEYRINGS, timeout: QUERY_TIMEOUT))
      result.stdout.lines.map(&.strip).select { |line| PACMAN_KEYRINGS.includes?(line) }
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      update = step.as(SystemUpdateStep)
      manager = update.package_manager
      timeout = update.timeout

      case manager
      in .zypper?
        prefix = ["sudo", "zypper", "--non-interactive"]
        refresh = Command.new(prefix + ["refresh"], timeout: timeout)
        return [refresh] if update.refresh_only?
        [refresh, Command.new(prefix + [update.dist_upgrade? ? "dup" : "update", "-y"], timeout: timeout)]
      in .dnf?
        # `dnf check-update` exits 100 when updates are available, which is the
        # answer to the question rather than a failure.
        if update.refresh_only?
          [Command.new(["sudo", "dnf", "check-update", "--refresh"],
            timeout: timeout, success_codes: Set{0, 100})]
        else
          [Command.new(["sudo", "dnf", "upgrade", "-y", "--refresh"], timeout: timeout)]
        end
      in .pacman?, .paru?, .yay?
        pacman_commands(update, [KEYRING_PLACEHOLDER])
      in .apt?
        refresh = Command.new(["sudo", "apt-get", "update"], timeout: timeout)
        return [refresh] if update.refresh_only?
        verb = update.dist_upgrade? ? "full-upgrade" : "upgrade"
        [refresh, Command.new(["sudo", "apt-get", verb, "-y"], timeout: timeout)]
      in .cargo?, .flatpak?
        # Not `[] of Command`. `run_commands` treats an empty sequence as done,
        # so a manager with no branch here reported `✔ ok` having run nothing,
        # and `RunSummary#ok?` then exited 0. `step_parser` rejects these two
        # before a step can be built, so this arm is unreachable in practice —
        # it exists so the `case` stays exhaustive and a new enum member fails
        # to compile here instead of failing mid-apply.
        raise ExecutionError.new(
          "No system-update commands defined for #{manager.config_name}")
      end
    end
  end
end
