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
    INSTALL_TIMEOUT = 10.minutes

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
        return [Command.new(argv, timeout: INSTALL_TIMEOUT, success_codes: success)]
      end

      [Command.new(manager.install_argv(item.key), timeout: INSTALL_TIMEOUT)]
    end

    # Packages batch; pre-install actions never do, since they have to finish
    # before any package is installed and each is its own tracked item.
    def batches?(step : Step, item : StepItem) : Bool
      item.item_type.package? && step.as(PackagesStep).package_manager.batches?
    end

    # The timeout grows with the list: the batch is doing the work the
    # per-package commands would have done, and each of those had
    # `INSTALL_TIMEOUT` to itself.
    def batch_command(step : Step, items : Array(StepItem)) : Command?
      manager = step.as(PackagesStep).package_manager
      return unless manager.batches?

      Command.new(manager.install_argv(items.map(&.key)), timeout: INSTALL_TIMEOUT * items.size)
    end
  end

  # `flatpak` — install applications from a remote.
  class FlatpakExecutor < StepExecutor
    INSTALL_TIMEOUT = 15.minutes

    def supports?(step : Step) : Bool
      step.is_a?(FlatpakStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      remote = step.as(FlatpakStep).remote
      [Command.new(["flatpak", "install", "-y", remote, item.key], timeout: INSTALL_TIMEOUT)]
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
    def supports?(step : Step) : Bool
      step.is_a?(SystemUpdateStep)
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
        argv = update.refresh_only? ? ["sudo", "pacman", "-Sy", "--noconfirm"] : ["sudo", "pacman", "-Syu", "--noconfirm"]
        [Command.new(argv, timeout: timeout)]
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
