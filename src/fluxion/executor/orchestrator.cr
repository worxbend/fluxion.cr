module Fluxion::Executor
  # Runs a profile.
  #
  # Ordering, skip decisions, failure propagation, and cancellation all live
  # here so the step executors stay ignorant of everything except their own
  # commands. That is what lets `dry-run` and `apply` be the same traversal
  # with one flag different.
  #
  # The orchestrator itself is reusable and holds only the collaborators it was
  # built with. Everything that belongs to one particular run — the options, the
  # listener, the summary being filled in, the cancellation signal, the state
  # recorder — lives on `Traversal`, which is created per run and thrown away
  # after it.
  #
  # Package batching lives in step_batch.cr and the state `Recorder` in
  # orchestrator_recorder.cr; both reopen this class.
  class Orchestrator
    getter runner : ShellRunner
    getter executors : ExecutorRegistry
    getter probes : ProbeRegistry

    def initialize(
      @runner : ShellRunner,
      @executors : ExecutorRegistry = ExecutorRegistry.default,
      @probes : ProbeRegistry = ProbeRegistry.default,
      @state : State::Store? = nil,
      @lock_pause : (Time::Span -> Nil)? = nil,
      @host : HostFacts? = nil,
    )
    end

    def run(profile : Profile, options : RunOptions, listener : ExecutionListener,
            cancellation : CancellationSignal = CancellationSignal.new) : RunSummary
      phases = selected_phases(profile, options)
      recorder = Recorder.new(@state, options)

      # What the profile's steps export is in force from the start, so a step
      # skipped as already done still leaves its tool on PATH for the next.
      RunEnvironment.declare(profile)

      # Every package manager command of the run waits out a lock another
      # process holds instead of failing on it; see `LockWaitingRunner`.
      runner = LockWaitingRunner.new(@runner, cancellation, pause: @lock_pause)
      Traversal.new(runner, @executors, @probes, options, listener, cancellation, recorder,
        @host || Host.facts).walk(profile, phases)
    end

    # A `--phase` or `--from-phase` that names no phase of the profile.
    #
    # Its own class because of who has to tell it apart: it is still an
    # `ExecutionError` to everything that rescues those, but the CLI reports
    # it as bad input (exit 2) rather than as something outside Fluxion having
    # failed (exit 5) — nothing ran, and the fix is on the command line.
    class UnknownPhaseError < ExecutionError
    end

    # The phases `--phase` and `--from-phase` leave in the run, in order.
    # Public because the sudo preflight asks the same question before the run
    # starts, and must get the same answer.
    def selected_phases(profile : Profile, options : RunOptions) : Array(Phase)
      phases = profile.ordered_phases

      unless options.only_phases.empty?
        unknown = options.only_phases.reject { |name| profile.phase?(name) }
        unless unknown.empty?
          raise UnknownPhaseError.new(
            "Unknown #{Text.singular_or_plural(unknown.size, "phase")}: #{unknown.join(", ")}. " \
            "Valid phases: #{profile.phases.map(&.name).join(", ")}")
        end
        return phases.select { |phase| options.only_phases.includes?(phase.name) }
      end

      if from = options.from_phase
        index = phases.index { |phase| phase.name == from }
        unless index
          raise UnknownPhaseError.new(
            "Unknown phase: #{from}. Valid phases: #{profile.phases.map(&.name).join(", ")}")
        end
        return phases[index..]
      end

      phases
    end

    # The items a run with these options would refuse for want of `--yes`,
    # as `step/item`: those that declare `confirm` and still have work to do.
    #
    # Asked before the run so it can be refused whole. Found out on the way,
    # the item failed where it stood — after everything ahead of it had been
    # done, which for an item that needs a second look before it runs is the
    # wrong moment to learn the run was never going to finish.
    #
    # A `when` that does not hold now leaves its step out, as the run would;
    # should an earlier step make it hold, the item is still refused when the
    # run reaches it.
    def awaiting_approval(profile : Profile, options : RunOptions) : Array(String)
      return [] of String if options.approved? || options.read_only?

      host = @host || Host.facts
      holds = ->(condition : Condition?) { @runner.unmet_reason(condition, host).nil? }
      still_to_do = pending(options)

      steps = selected_phases(profile, options).select { |phase| holds.call(phase.condition) }.flat_map(&.steps)
      steps.select { |step| holds.call(step.condition) }.flat_map do |step|
        executor = @executors.for(step)
        next [] of String unless executor

        executor.items(step)
          .select { |item| step.requires_approval?(item.key) && still_to_do.call(item) }
          .map { |item| "#{step.name}/#{item.key}" }
      end
    end

    # Answers, before a run starts, whether that run would execute an item.
    #
    # The sudo preflight asks, so that a profile with nothing left to do as
    # root is not asked for a password just to be told so. It has to reach the
    # answer the run reaches (`Traversal#decide_skip`): the probe where one
    # exists, and for an item nothing can probe the record of having applied
    # it. Asking the probes alone called every recorded `sudo` command
    # pending, and a converged profile holding one prompted on every apply
    # and then did nothing.
    #
    # Where the run would have more to go on — a step-wide `probeCommand`
    # answered once, a pre-install action that follows its packages — this
    # says "would run": a prompt too many costs a password, one too few fails
    # the step.
    def pending(options : RunOptions) : StepItem -> Bool
      return ->(_item : StepItem) { true } unless options.mode.probes?

      recorder = Recorder.new(@state, options)
      ->(item : StepItem) do
        if recorder.outdated?(item)
          true
        elsif @probes.probeable?(item)
          status = @probes.probe(item, @runner)
          if status.installed?
            false
          elsif State.answers_for?(status)
            # Only root could look, and this is asked before there is a
            # credential: the record answers, as it will in the run.
            recorder.recorded(item).nil?
          else
            true
          end
        else
          recorder.recorded(item).nil?
        end
      end
    end

    # One run of one profile.
    #
    # Every method below used to be a private method on `Orchestrator` taking
    # the same five arguments — options, listener, summary, cancellation,
    # recorder — and passing them on to the next one. Six methods carried that
    # convoy, which made every signature three lines long, made the one genuine
    # argument of each method hard to pick out among the passengers, and left
    # `recorder` typed as nilable purely so the signatures were easier to write.
    # Holding them as fields of an object that exists for the length of one run
    # says the same thing once.
    private class Traversal
      def initialize(
        @runner : ShellRunner,
        @executors : ExecutorRegistry,
        @probes : ProbeRegistry,
        @options : RunOptions,
        @listener : ExecutionListener,
        @cancellation : CancellationSignal,
        @recorder : Recorder,
        @host : HostFacts,
      )
        @summary = RunSummary.new
        @batch = StepBatch.new([] of StepItem)
        @phase_changed_host = false
        @phase_tolerated_failures = false
      end

      def walk(profile : Profile, phases : Array(Phase)) : RunSummary
        # Before anything touches the host: a state file that cannot be read
        # is the one thing that says which one-off commands already ran.
        @recorder.check_state!

        begin
          # A source setup configures a repository the packages that follow
          # depend on. Each runs just before the first step that needs it
          # (source_setups.cr), not here.
          defer_source_setups(profile)

          run_phases(phases)
          clear_resume_point if finished_everything?
        ensure
          # State is written as each item finishes, so there is nothing to
          # flush here — only what went wrong doing so to pass on.
          @recorder.warnings.each { |warning| @summary.warn(warning) }
        end

        @summary
      end

      # Clearing the resume point says "there is nothing left to do". A
      # cancelled run reaches here with no phases selected — a profile whose
      # every phase was filtered out — and has plenty left to do. So has a run
      # restricted with `--phase` or `--from-phase`: it finished what it was
      # asked for, which says nothing about the rest of the profile.
      private def finished_everything? : Bool
        @summary.next_phase.nil? && @summary.ok? && !@cancellation.cancelled? && !@options.partial?
      end

      private def clear_resume_point : Nil
        @recorder.resume_at(nil)
      end

      # The phase traversal proper: ordering, blocking, guards, and what each
      # outcome means for the rest of the run.
      #
      # No phase is skipped whole on the strength of state. A phase recorded
      # as completed used to be, which is how a package removed after the run
      # stayed "done": every item is offered to its probe instead, and a
      # converged phase costs its probes and nothing else.
      private def run_phases(phases : Array(Phase)) : Nil
        phases.each do |phase|
          if @cancellation.cancelled?
            cancel_at(phase.name)
            break
          end

          if blocked_by = blocking_dependency(phase)
            @summary.blocked_phases << phase.name
            @listener.on_event(ExecutionEvent.phase_blocked(phase.name, blocked_by))
            next
          end

          if reason = unmet_reason(phase.condition)
            skip_phase(phase, reason)
            next
          end

          break if settle_phase(phases, phase) == Traversal::Stop
        end
      end

      # Runs a phase that is due and applies what its outcome means: what is
      # recorded, what is reported, and whether later phases still run.
      private def settle_phase(phases : Array(Phase), phase : Phase) : Traversal
        fingerprint = State::Fingerprint.of(phase)
        outcome = run_phase(phase)
        settle_logout(phase, outcome)

        case outcome
        in .completed?
          @recorder.phase_completed(phase, fingerprint)
        in .degraded?
          # Ran to its end with failures the profile said to tolerate. Not
          # recorded as completed, because it is not; not in `failed_phases`
          # either, because nothing that depends on it is blocked.
          @recorder.phase_failed(phase, fingerprint)
        in .failed?
          @recorder.phase_failed(phase, fingerprint)
          @summary.failed_phases << phase.name
          @listener.on_event(ExecutionEvent.phase_failed(phase.name))
        in .logout_required?
          return settle_logout_required(phases, phase, fingerprint)
        in .halted?
          # An interrupt step. The checkpoint itself is on record as passed,
          # so the resume point is this same phase: the next run walks it
          # again, skips what is done, passes the checkpoint and reaches the
          # steps after it.
          @summary.next_phase = phase.name
          @recorder.resume_at(phase.name)
          return Traversal::Stop
        in .cancelled?
          cancel_at(phase.name)
          return Traversal::Stop
        end
        Traversal::Continue
      end

      private def settle_logout_required(phases : Array(Phase), phase : Phase, fingerprint) : Traversal
        # The phase ran to the end, so it is recorded like any other that
        # did — completed, unless it carried failures it tolerated.
        if @phase_tolerated_failures
          @recorder.phase_failed(phase, fingerprint)
        else
          @recorder.phase_completed(phase, fingerprint)
        end
        # A preview says that the apply would stop here and carries on,
        # as it does at an interrupt: stopping would leave every phase
        # after this one undescribed, on the fresh machine where the
        # preview matters most.
        return Traversal::Continue if @options.read_only?

        @summary.logout_required = true
        stop_before_next(phases, phase)
        Traversal::Stop
      end

      private def stop_before_next(phases : Array(Phase), phase : Phase) : Nil
        @summary.next_phase = phases[(phases.index(phase) || 0) + 1]?.try(&.name)
        @recorder.resume_at(@summary.next_phase)
      end

      # The single exit for cancellation, so every path that notices the signal
      # records the same resume point and announces it the same way.
      #
      # `ExecutionEvent.cancelled` is the only thing that makes
      # `CLI::Reporter` print "Stopped at your request; state was saved" and
      # the TUI show its cancellation notice, and a real Ctrl-C almost always
      # arrives while a step is running rather than between two phases — so
      # both paths come through here.
      private def cancel_at(phase_name : String) : Nil
        @summary.next_phase = phase_name
        @recorder.resume_at(phase_name)
        @listener.on_event(ExecutionEvent.cancelled(phase_name, phase_name))
      end

      # The dependency that stops this phase running, or nil.
      #
      # A phase blocked by one that was itself blocked is blocked too, which is
      # what keeps a failure early on from being followed by a cascade of steps
      # running against a machine that is not in the state they assume.
      private def blocking_dependency(phase : Phase) : String?
        phase.depends_on.find do |dependency|
          @summary.failed_phases.includes?(dependency) ||
            @summary.blocked_phases.includes?(dependency)
        end
      end

      # Why a `when` guard does not hold right now, or nil when it does (or
      # there is none).
      #
      # Asked when the phase or step is about to run, through the same runner
      # that runs the commands, so a guard on a tool sees what the run has
      # installed so far. The host facts in it were already checked when the
      # profile was loaded and cannot have changed since.
      private def unmet_reason(condition : Condition?) : String?
        reason = @runner.unmet_reason(condition, @host)
        return unless reason

        # A preview installs nothing, so a tool an earlier step would have
        # provided is still missing when the guard is asked. Saying only
        # "skipped" would be describing the preview, not the apply.
        @options.read_only? ? "when.#{reason} (yet; asked again when an apply gets here)" : "when.#{reason}"
      end

      # A phase whose guard is unmet did nothing wrong and nothing at all: it
      # is neither failed nor recorded, and what depends on it still runs.
      private def skip_phase(phase : Phase, reason : String) : Nil
        @listener.on_event(ExecutionEvent.phase_started(phase.name))
        phase.steps.each { |step| skip_step(step, "phase #{phase.name} #{reason}") }
        @listener.on_event(ExecutionEvent.phase_completed(phase.name))
      end

      # Reports every item of a step as skipped, for the one reason they share.
      private def skip_step(step : Step, reason : String) : Nil
        @listener.on_event(ExecutionEvent.step_started(step.name))
        keys = step.items.map(&.key)
        keys = [step.name] if keys.empty?
        keys.each do |key|
          @listener.on_event(ExecutionEvent.item_started(step.name, key))
          result = StepResult::Skipped.left_out(key, reason)
          @listener.on_event(ExecutionEvent.item_completed(step.name, key, result))
          @summary.record(result)
        end
        @listener.on_event(ExecutionEvent.step_completed(step.name))
      end

      # What a failure stops depends on how the profile declared the thing
      # that failed:
      #
      # * An item of a step with `continueOnError: true` — the default for a
      #   list of independent things, such as packages — is tolerated. The
      #   rest of the step, the phase and its dependents carry on; the failure
      #   is still counted, and still fails the run's exit code.
      # * A step with `continueOnError: false` is required. Its remaining
      #   items do not run, the phase is failed, and every phase that depends
      #   on it is blocked.
      # * A phase with `execution.continueOnError: false` tolerates nothing:
      #   the first failure of either sort ends the phase there. With the
      #   default `true` its remaining steps still run.
      #
      # It used to be that any failed item failed the phase and blocked its
      # dependents, so one mistyped package name in `base` stopped the desktop,
      # development and dotfiles phases from being attempted at all.
      private def run_phase(phase : Phase) : PhaseOutcome
        @listener.on_event(ExecutionEvent.phase_started(phase.name))
        failed = false
        @phase_changed_host = false
        @phase_tolerated_failures = false

        phase.steps.each do |step|
          return PhaseOutcome::Cancelled if @cancellation.cancelled?

          # Before the interrupt branch: a checkpoint guarded on a tool —
          # "log in again for the docker group", `when: {commandExists:
          # docker}` — is not a checkpoint on a machine without it. Obeyed
          # anyway, it stopped the run for nothing and was then on record as
          # passed, so it did not stop the run the day docker arrived.
          if reason = unmet_reason(step.condition)
            skip_step(step, reason)
            next
          end

          if step.is_a?(InterruptStep)
            case checkpoint(step, failed || @phase_tolerated_failures)
            in Checkpoint::Passed  then next
            in Checkpoint::Stopped then return PhaseOutcome::Halted
            in Checkpoint::Refused then return PhaseOutcome::Failed
            end
          end

          outcome = run_step(step)

          # Asked after every step, including the last, because the check at the
          # top of the loop cannot see a cancellation that arrived *during* a
          # step: `run_step` abandons its item loop on the signal and
          # reports success — nothing failed — which is indistinguishable from
          # every item having run. Without this the phase would be announced and
          # recorded as completed.
          #
          # It comes before the failure handling because a signal that arrives
          # during a step which also had a failed item is still a stop the user
          # asked for: the `failed?` arm in `settle_phase` records no resume point,
          # while a phase stopped part-way through has to be resumable from
          # itself.
          return PhaseOutcome::Cancelled if @cancellation.cancelled?
          next unless outcome.failed?

          if required?(step) || !phase.continue_on_step_error?
            failed = true
          else
            @phase_tolerated_failures = true
          end
          return PhaseOutcome::Failed unless phase.continue_on_step_error?
        end

        # Before the logout branch below: a failed phase points no resume at
        # the phase after it.
        return PhaseOutcome::Failed if failed

        @listener.on_event(ExecutionEvent.phase_completed(phase.name))

        return PhaseOutcome::LogoutRequired if prompt_logout(phase)

        @phase_tolerated_failures ? PhaseOutcome::Degraded : PhaseOutcome::Completed
      end

      # Asks for the logout a finished phase declares, when one is due. Returns
      # whether it asked.
      #
      # A phase that ran nothing has nothing for the user to log out of:
      # every item skipped on a probe or on state, or only asserts
      # re-checked. Asking anyway would stop a converged host at the
      # checkpoint with exit 75 on every run. Unless an earlier run changed
      # the host and stopped before the end of the phase: that logout is
      # still owed (see `settle_logout`).
      private def prompt_logout(phase : Phase) : Bool
        policy = phase.restart_policy
        return false unless policy.is_a?(RestartPolicy::PromptLogout)
        return false unless @phase_changed_host || @recorder.logout_owed?(phase)

        message = policy.message
        if @options.read_only?
          message += "\nAn apply stops after this phase and is run again after the logout; " \
                     "the phases after it are previewed below."
        end
        @listener.on_event(ExecutionEvent.restart_required(phase.name, message))
        true
      end

      # Whether a failure in this step fails its phase. A kind nothing can
      # carry out always does: that is not one package failing to install.
      private def required?(step : Step) : Bool
        !step.continue_on_error? || @executors.for(step).nil?
      end

      # An interrupt is a control step, not work: it stops the run so the user
      # can do what only they can — log out, reboot — and run Fluxion again.
      #
      # It stops a run once. Reaching it is recorded, and the next run walks
      # straight past it to the steps behind. Before that record existed the
      # next run stopped at the same place again, on every run, and nothing
      # after an interrupt in its phase could ever be reached.
      #
      # A preview describes it instead of obeying it: stopping there would
      # leave everything after the checkpoint undescribed, which is the
      # opposite of what a dry run is for.
      private def checkpoint(step : InterruptStep, phase_has_failures : Bool) : Checkpoint
        if @recorder.checkpoint_passed?(step)
          report_single_item(step.name, StepResult::Skipped.new(step.name, "checkpoint already passed"))
          return Checkpoint::Passed
        end

        if @options.read_only?
          preview_interrupt(step)
          return Checkpoint::Passed
        end

        # "Log out and carry on" is the wrong advice when what came before
        # the checkpoint did not all work, and marking the checkpoint passed
        # would let the next run sail past it. The phase fails here instead;
        # the checkpoint is still ahead once the failure is fixed.
        if phase_has_failures
          report_single_item(step.name, StepResult::Skipped.left_out(step.name,
            "checkpoint not reached: an earlier step of this phase failed"))
          return Checkpoint::Refused
        end

        # A failure tolerated in an earlier phase leaves the run failed (exit
        # 5, not the checkpoint's own code), and whoever acts on that — fixes
        # the package, runs again — has not been told to log out. The run
        # still stops here: nothing behind a checkpoint may run before the
        # stop it asked for. But it is only on record as passed when the run
        # that reached it can say "stopped at the checkpoint, nothing wrong".
        clean = @summary.ok?
        halt(step, clean)
        @recorder.checkpoint_reached(step) if clean
        Checkpoint::Stopped
      end

      private def preview_interrupt(step : InterruptStep) : Nil
        result = StepResult::DryRun.new(step.name,
          ["interrupt", step.name, "exit", step.exit_code.to_s, "—", step.message])
        report_single_item(step.name, result)
      end

      private def halt(step : InterruptStep, clean : Bool) : Nil
        # One line each: the instructions are a list of things to do, and
        # run together after the message they read as one garbled sentence.
        message = String.build do |io|
          io << step.message
          step.instructions.each { |instruction| io << "\n- " << instruction }
          unless clean
            io << "\n(Something failed earlier in this run, so this checkpoint is not counted as passed: " \
                  "the next run stops here once more.)"
          end
        end

        report_single_item(step.name, StepResult::Paused.new(step.name, message, step.exit_code))
      end

      # Carries out a step's items. `Failed` when the step should be treated as
      # failed.
      private def run_step(step : Step) : StepOutcome
        executor = @executors.for(step)
        return report_missing_executor(step.name, "step", step.kind) unless executor
        return StepOutcome::Failed if block_on_failed_source(step)

        @listener.on_event(ExecutionEvent.step_started(step.name))
        any_failed = false
        items = executor.items(step)
        @batch = StepBatch.new(items)

        begin
          items.each_with_index do |item, index|
            if @cancellation.cancelled?
              settle_covered(step, executor, items[index..])
              break
            end

            result = run_item(step, item, executor, items[(index + 1)..])
            record(step, item, result)
            next unless result.is_a?(StepResult::Failure)

            any_failed = true
            next if step.continue_on_error?
            settle_covered(step, executor, items[(index + 1)..])
            break
          end
        ensure
          @listener.on_event(ExecutionEvent.step_completed(step.name))
        end

        any_failed ? StepOutcome::Failed : StepOutcome::Succeeded
      end

      # `later` is the rest of the step's items, which a batch may take on.
      private def run_item(step : Step, item : StepItem, executor : StepExecutor,
                           later : Array(StepItem)) : StepResult
        @listener.on_event(ExecutionEvent.item_started(step.name, item.key))

        # Done by a batch an earlier item ran, or described by its preview.
        return completed(step.name, item.key, covered_result(item)) if @batch.covers?(item)

        if decision = skip_decision(item)
          return completed(step.name, item.key, StepResult::Skipped.new(item.key, decision))
        end

        batch = plan_batch(step, item, executor, later)
        return preview_run(step, item, executor, batch) if @options.read_only?

        # Fluxion does not prompt for `confirm` items in either plain or TUI
        # mode: a run that waits for input is a run that hangs unattended.
        if step.requires_approval?(item.key) && !@options.approved?
          return completed(step.name, item.key, StepResult::Failure.new(item.key,
            "explicit confirmation required; re-run with --yes", 2))
        end

        if batch && (installed = run_batch(step, item, executor, *batch))
          return completed(step.name, item.key, installed)
        end

        execute_item(step, item, executor)
      end

      private def covered_result(item : StepItem) : StepResult
        return StepResult::DryRun.new(item.key, [] of String) if @options.read_only?
        StepResult::Success.new(item.key, Time::Span.zero)
      end

      # What a dry run says about an item, or about the batch it starts.
      private def preview_run(step : Step, item : StepItem, executor : StepExecutor, batch) : StepResult
        if step.requires_approval?(item.key) && !@options.approved?
          @listener.on_event(ExecutionEvent.item_output(step.name, item.key,
            "declares `confirm`: an apply runs this only with --yes, and refuses to start without it"))
        end
        preview = batch ? StepResult::DryRun.new(item.key, batch[0].preview) : preview_item(step, item, executor)
        @batch.cover(batch[1]) if batch
        completed(step.name, item.key, preview)
      end

      # The one place a `Fluxion::Error` from an executor becomes a failed
      # item.
      #
      # Twelve executors rescue it themselves and return a Failure, while the
      # base `execute` does not — so whether a trust or execution error failed
      # one item or unwound the whole run depended on whether that kind
      # happened to override `execute`. Catching it here gives every kind the
      # same contract, and leaves the ones that already rescue doing no harm.
      private def execute_item(step : Step, item : StepItem, executor : StepExecutor) : StepResult
        result = begin
          executor.execute(step, item, @runner) do |line|
            @listener.on_event(ExecutionEvent.item_output(step.name, item.key, line))
          end
        rescue error : Error
          StepResult::Failure.new(item.key, error.message || error.class.name, 1)
        end

        completed(step.name, item.key, result)
        @listener.on_event(ExecutionEvent.error(step.name, item.key, result)) if result.is_a?(StepResult::Failure)
        result
      end

      # A kind that delegates its plan runs the delegate's read-only mode here,
      # so its lines reach the listener the way a real run's would. A plan the
      # delegate refuses comes back as a failure, like any other failed item.
      private def preview_item(step : Step, item : StepItem, executor : StepExecutor) : StepResult
        executor.preview(step, item, @runner) do |line|
          @listener.on_event(ExecutionEvent.item_output(step.name, item.key, line))
        end
      rescue error : Error
        StepResult::Failure.new(item.key, error.message || error.class.name, 1)
      end

      # Announces an item's outcome and hands it back, so the callers above read
      # as "this is what happened" rather than as three lines of event plumbing
      # repeated once per branch.
      private def completed(step_name : String, key : String, result : StepResult) : StepResult
        @listener.on_event(ExecutionEvent.item_completed(step_name, key, result))
        result
      end

      # Whether this item can be skipped, and on what evidence.
      #
      # Remembered for the length of the step, because planning a batch asks
      # it of every later item before those items are reached, and a batch
      # that has just installed them must not be answered by a fresh probe
      # that would call them skipped.
      private def skip_decision(item : StepItem) : String?
        return unless @options.mode.probes?

        @batch.decisions.fetch(item.key) do
          @batch.decisions[item.key] = decide_skip(item)
        end
      end

      # Why this item need not run, or nil when it must.
      #
      # The host first. Where a probe answers, its answer is the whole answer:
      # present means skip, absent means run, and what state remembers does
      # not come into it — state trusted over the host is how a package
      # removed by hand stayed "installed".
      #
      # State speaks only for an item nothing can probe: a command with no
      # `probeCommand` has no footprint to look for. Having run it once, for
      # the same content, is then the only evidence there is, and running a
      # one-off command again on no evidence is worse than trusting it.
      #
      # A probe that exists and could not answer this time is not that case.
      # The item runs: every kind with a probe is safe to run again, and a
      # record of last month's success is no reason to believe a host that
      # cannot be asked — the tool the probe needs may be exactly what went
      # missing.
      #
      # For a probed item state can only overrule a skip, never grant one:
      # recorded under content that has since changed, it runs before any
      # probe is asked.
      private def decide_skip(item : StepItem) : String?
        return preparation_skip(item) if item.item_type.package_action?

        # A probe says what is on the host, not whether it is what the profile
        # now asks for. For a step whose work is decided by a file — a
        # binstaller profile, a dotbot config — the binaries from the old
        # version of that file satisfy any probe, so an item recorded under
        # different content has to run whatever the probe would say.
        return if @recorder.outdated?(item)

        if @probes.probeable?(item)
          status = probe(item)
          return status.to_s if status.installed?
          return unless State.answers_for?(status)

          # The one probe state may answer for: it works, and only root could
          # have looked. This run holds no sudo credential — nothing else in
          # it needed one — so the item, run, could only fail to get one.
          return @recorder.recorded(item).try do |record|
            "already applied (recorded #{record.installed_at.to_s("%Y-%m-%d")}; #{status.as(InstallationStatus::Unknown).reason})"
          end
        end

        @recorder.recorded(item).try do |record|
          "already applied (recorded #{record.installed_at.to_s("%Y-%m-%d")}; no probe to ask)"
        end
      end

      # A pre-install action — `pacman -Syu`, `apt-get update` — prepares for
      # the packages of its step, so it runs exactly when one of them is going
      # to be installed. It has no state of its own to be "done" in: recorded
      # once, it was skipped for ever, and the package added to the list a
      # month later was installed against a month-old database.
      private def preparation_skip(action : StepItem) : String?
        packages = @batch.items.reject(&.item_type.package_action?)
        return if packages.any? { |package| skip_decision(package).nil? }

        "nothing to install"
      end

      # A step's own `probeCommand` answers for the whole step, so it is asked
      # once, at the first item that needs it — before any item of the step
      # has run, since every item is decided before it runs — and that answer
      # stands for the rest of the step. Asked again per item, a probe that the
      # first script made true reported the scripts after it as already
      # installed, and they never ran.
      private def probe(item : StepItem) : InstallationStatus
        return @probes.probe(item, @runner) unless @probes.answers_for_step?(item)

        @batch.step_probe ||= @probes.probe(item, @runner)
      end

      # Reports a kind nothing can carry out as a failed step of one item, and
      # returns that outcome so a caller can hand it straight back. Both callers — an unknown step kind and an unknown source-setup
      # kind — reported this identically before; the only thing that differed
      # was the noun in the message.
      private def report_missing_executor(name : String, noun : String, kind : String) : StepOutcome
        result = StepResult::Failure.new(name, "no executor for #{noun} kind '#{kind}'", 1)

        @listener.on_event(ExecutionEvent.step_started(name))
        @listener.on_event(ExecutionEvent.item_completed(name, name, result))
        @listener.on_event(ExecutionEvent.step_completed(name))
        @summary.record(result)
        StepOutcome::Failed
      end

      # An interrupt: a control step whose whole existence is one result. It is
      # announced as an item so the reporters and the TUI tree, which are built
      # around items, have something to show.
      private def report_single_item(name : String, result : StepResult) : Nil
        @listener.on_event(ExecutionEvent.item_started(name, name))
        @listener.on_event(ExecutionEvent.item_completed(name, name, result))
        @summary.record(result)
      end

      private enum Checkpoint
        # Not a stop: already passed on an earlier run, or only previewed.
        Passed
        # Stopped the run, and recorded as passed for the next one.
        Stopped
        # Not reached, because the phase had failures before it.
        Refused
      end

      private enum StepOutcome
        Succeeded
        Failed
      end

      private enum Traversal
        Continue
        Stop
      end

      private enum PhaseOutcome
        Completed
        # Ran to the end with failures the profile tolerates.
        Degraded
        Failed
        LogoutRequired
        Halted
        Cancelled
      end
    end
  end
end
