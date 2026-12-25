module Fluxion::Executor
  # `state: absent` — remove one package, if it is there.
  class PackageRemovalExecutor < StepExecutor
    REMOVE_TIMEOUT = 10.minutes

    def initialize(@probe : Probe = PackageRemovalProbe.new)
    end

    def supports?(step : Step) : Bool
      step.is_a?(PackageRemovalStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      [Command.new(step.as(PackageRemovalStep).removal_argv(item.key), timeout: REMOVE_TIMEOUT)]
    end

    # Asks before removing, whatever the run mode. pacman and flatpak both
    # fail on a package that is not installed, so without the question the
    # second apply of a profile would report as failed the very state the
    # profile asks for.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      if @probe.probe(item, runner).installed?
        return StepResult::Skipped.new(item.key, PackageRemovalProbe::ABSENT)
      end
      run_commands(step, item, runner) { |line| sink.call(line) }
    end
  end
end
