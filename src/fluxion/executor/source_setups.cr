module Fluxion::Executor
  # `spec.sources` for `Orchestrator::Traversal`: each declared repository or
  # remote is set up immediately before the first step that installs with its
  # package manager.
  #
  # They used to run as a prelude, before any phase. That is too early for the
  # one manager a profile may have to install first: on Arch, flatpak comes
  # from a pacman step, so a fresh machine failed `flatpak remote-add` with
  # "command not found" and the run stopped before installing anything — the
  # shipped Arch example included. Just before first use is the latest point
  # that still keeps the promise the section makes, and it is the same rule
  # for every manager.
  class Orchestrator
    private class Traversal
      # Setups not yet run, in declaration order.
      @pending_sources = [] of SourceSetup

      # The setup that failed for a manager, by manager.
      @failed_sources = {} of PackageManager => String

      private def defer_source_setups(profile : Profile) : Nil
        @pending_sources = profile.source_setups.dup
        @failed_sources.clear
      end

      # Runs the setups `step` depends on and returns whether one of them —
      # now or for an earlier step — failed, in which case the step is
      # reported as failed without running: the packages it names would come
      # from a repository that was never configured.
      #
      # A preview has nothing to block on; it describes the setup and moves on.
      private def block_on_failed_source(step : Step) : Bool
        manager = step.item_package_manager.try { |value| source_manager(value) }
        return false unless manager

        run_due_sources(manager)
        failed = @failed_sources[manager]?
        return false if failed.nil? || @options.read_only?

        report_blocked_by_source(step, failed)
        true
      end

      private def run_due_sources(manager : PackageManager) : Nil
        due, @pending_sources = @pending_sources.partition { |setup| setup.package_manager == manager }

        due.each do |setup|
          break if @cancellation.cancelled? || @failed_sources.has_key?(manager)
          next unless run_source(setup).failed?

          # A setup that failed *because* the user interrupted it is a
          # cancellation, which the phase loop owns, not a failure.
          @failed_sources[manager] = setup.name unless @cancellation.cancelled?
        end
      end

      private def run_source(setup : SourceSetup) : StepOutcome
        return run_step(setup.step) if @executors.for(setup.step)

        report_missing_executor(setup.name, "source", setup.step.kind)
      end

      private def report_blocked_by_source(step : Step, source : String) : Nil
        result = StepResult::Failure.new(step.name,
          "not run: source setup '#{source}' failed, and this step installs from it", 1)

        @listener.on_event(ExecutionEvent.step_started(step.name))
        @listener.on_event(ExecutionEvent.item_completed(step.name, step.name, result))
        @listener.on_event(ExecutionEvent.step_completed(step.name))
        @summary.record(result)
      end

      # AUR helpers drive pacman underneath, so a pacman source is theirs too —
      # the same folding `Config::Manifest` applies when it decides which
      # sections a profile needs.
      private def source_manager(manager : PackageManager) : PackageManager
        manager.aur? ? PackageManager::Pacman : manager
      end
    end
  end
end
