module Fluxion::Executor
  # The state bookkeeping an `Orchestrator` run writes through, and the
  # traversal methods that feed it. Kept apart from orchestrator.cr so the
  # traversal itself reads in one sitting.
  class Orchestrator
    private class Traversal
      # One item's outcome, into the summary, the state and the logout rule.
      private def record(step : Step, item : StepItem, result : StepResult) : Nil
        @summary.record(result)
        @recorder.item_succeeded(item, result) if result.is_a?(StepResult::Success)
        # Found in place, by its probe or by its executor: so that the next
        # edit has a record to be outdated against, and this one no longer is.
        @recorder.item_adopted(item) if result.is_a?(StepResult::Skipped) && result.in_place?
        @phase_changed_host ||= changes_host?(step, result)
      end

      # Whether this result did (or, in a preview, would do) work a logout
      # could be needed for. A check changes nothing, so an assert does not
      # count however it ends.
      private def changes_host?(step : Step, result : StepResult) : Bool
        return false if step.rechecked_every_run?
        result.is_a?(StepResult::Success) || result.is_a?(StepResult::DryRun)
      end

      # Carries a prompt-logout phase's owed logout across runs.
      #
      # `@phase_changed_host` only sees this run. A phase that added the user
      # to `docker`, then failed on a later item or was interrupted, asked for
      # nothing; once the user fixed that item and ran again, every item was
      # skipped, so no logout was asked for either, though the group change
      # still needed one. The debt is written to state until a run asks.
      private def settle_logout(phase : Phase, outcome : PhaseOutcome) : Nil
        return unless phase.restart_policy.is_a?(RestartPolicy::PromptLogout)

        if outcome.logout_required?
          @recorder.logout_requested(phase)
        elsif @phase_changed_host && !outcome.completed?
          @recorder.owe_logout(phase)
        end
      end
    end

    # Writes state as the run goes, one item at a time.
    #
    # State used to be buffered and written once, from an `ensure` at the end
    # of the run. That `ensure` never ran for the runs that needed it most: a
    # second Ctrl-C exits from the signal handler, and SIGKILL, the OOM killer
    # and a power cut unwind nothing. Forty minutes into a bootstrap, all of
    # it was forgotten. A write per finished item is an atomic rename of a
    # small file — nothing beside the package install it follows.
    #
    # Nothing is recorded for a read-only run: a dry run that claimed work was
    # done would make the next real run skip it.
    private class Recorder
      # What went wrong reading or writing state, for the run's summary. Never
      # swallowed: a run that finishes green having recorded nothing redoes
      # every one-off command the next time, and nobody was told why.
      getter warnings = [] of String

      def initialize(@store : State::Store?, @options : RunOptions)
        @document = nil.as(State::Document?)
        @loaded = false
        @load_error = nil.as(String?)
        @save_failed = false
      end

      # Refuses a live run whose state file exists and cannot be read.
      #
      # The file is what says which commands with no probe have already run.
      # Carrying on without it would run every one of them again — and then
      # either overwrite a file a newer Fluxion wrote or record nothing at
      # all. A preview changes nothing, so it only says so and carries on.
      def check_state! : Nil
        document
        problem = @load_error
        return unless problem

        unless @options.read_only?
          raise ExecutionError.new(
            "#{problem}\nNothing was changed. Repair the file, or discard it with " \
            "`fluxion state reset #{@options.profile_name} --force` and run again.")
        end

        @warnings << "#{problem} — previewing without it; items with no probe are shown as not yet applied"
      end

      # What a prior run recorded about this item, if anything.
      #
      # Only the orchestrator's last resort — see `Traversal#decide_skip` —
      # and nothing is answered unless the run mode trusts state at all: a
      # `--re-probe` run consults live probes only and `--force` consults
      # nothing. The rule lives here, next to the document it governs, rather
      # than in the caller: a caller that forgot it would silently get
      # state-trusting behaviour in every mode.
      #
      # A check answers for the host as it is now and work that is never
      # finished is never done, so neither is answered from state — including
      # from records a state file written before those rules already holds.
      #
      # Answered from the document the recorder already holds: the store's
      # own lookup re-reads and re-parses the whole file on every call.
      def recorded(item : StepItem) : InstallationStatus::InstalledFromState?
        return unless @options.mode.trusts_state?
        return if never_settled?(item)

        record = document.try(&.applied(item))
        return unless record

        InstallationStatus::InstalledFromState.new(item.key, record.completed_at, record.version)
      end

      # Whether the item was applied from different input than it has now: a
      # record exists, and the digest of what decides the item's work — see
      # `Step#item_digest` — is no longer the one recorded with it.
      #
      # Asked in every mode, unlike `recorded`. That one decides whether state
      # may stand in for a probe; this one is evidence a probe cannot have.
      def outdated?(item : StepItem) : Bool
        expected = item.content_digest
        return false unless expected

        record = document.try(&.find(item.step_name, item.key, item.item_type.json_name))
        !record.nil? && record.checksum != expected
      end

      # Remembers the input an item was found already satisfied under: by its
      # probe, or by its own executor looking and answering "nothing to do".
      #
      # A machine set up before Fluxion — by hand, or by the scripts a profile
      # replaces — passes every probe on the first apply, so nothing runs and
      # nothing was recorded. The next edit to the delegated config then had no
      # record to be `outdated?` against, and the probe, still satisfied by
      # the old binaries, skipped it for good. Only items with a digest need
      # this: for the rest the probe is the whole answer.
      #
      # A record that is there under other input is brought up to date. That
      # is the outdated item whose executor found nothing to do — an addon
      # already at its pin, a command whose `creates` path exists. Left as it
      # was, the item stayed outdated for good: sent past its probe to the
      # executor on every apply, and listed by every dry run as about to run.
      def item_adopted(item : StepItem) : Nil
        return if never_settled?(item)
        digest = item.content_digest
        return unless digest

        change do |state|
          existing = state.find(item.step_name, item.key, item.item_type.json_name)
          next false if existing && existing.checksum == digest

          state.record(State::ItemRecord.new(
            profile: @options.profile_name,
            step: item.step_name,
            item_key: item.key,
            item_type: item.item_type.json_name,
            completed_at: existing.try(&.completed_at) || Time.utc,
            version: existing.try(&.version),
            checksum: digest,
          ))
          true
        end
      end

      def item_succeeded(item : StepItem, result : StepResult::Success) : Nil
        return if never_settled?(item)

        change do |state|
          state.record(State::ItemRecord.new(
            profile: @options.profile_name,
            step: item.step_name,
            item_key: item.key,
            item_type: item.item_type.json_name,
            completed_at: Time.utc,
            version: result.detected_version,
            checksum: item.content_digest,
          ))
          true
        end
      end

      def phase_completed(phase : Phase, fingerprint : String) : Nil
        record_phase(phase, PhaseStatus::Completed, fingerprint)
      end

      def phase_failed(phase : Phase, fingerprint : String) : Nil
        record_phase(phase, PhaseStatus::Failed, fingerprint)
      end

      # Whether an earlier run changed the host in this prompt-logout phase and
      # stopped before the phase finished, so the logout was never asked for.
      # Read in every mode: it is a fact about a request, not about the host.
      def logout_owed?(phase : Phase) : Bool
        document.try(&.pending_logout.includes?(phase.name)) || false
      end

      def owe_logout(phase : Phase) : Nil
        change do |state|
          next false if state.pending_logout.includes?(phase.name)
          state.pending_logout << phase.name
          true
        end
      end

      def logout_requested(phase : Phase) : Nil
        change { |state| !state.pending_logout.delete(phase.name).nil? }
      end

      # Whether an earlier run already stopped at this interrupt step. Read in
      # every mode, `--force` included, for the same reason as `logout_owed?`:
      # it is a fact about what the user was asked, not about the host, and a
      # run that stopped there again could never get past it.
      def checkpoint_passed?(step : InterruptStep) : Bool
        document.try(&.passed_checkpoints.includes?(step.name)) || false
      end

      def checkpoint_reached(step : InterruptStep) : Nil
        change do |state|
          next false if state.passed_checkpoints.includes?(step.name)
          state.passed_checkpoints << step.name
          true
        end
      end

      def resume_at(phase : String?) : Nil
        change do |state|
          next false if state.next_phase == phase
          state.next_phase = phase
          true
        end
      end

      # Takes the enum rather than a string so the four recordable outcomes come
      # from one place. `PhaseRecord` still stores the spelling, because the
      # state file is a compatibility surface — the Java implementation's files
      # are read directly — and its shape is not ours to change here.
      private def record_phase(phase : Phase, status : PhaseStatus, fingerprint : String) : Nil
        change do |state|
          state.record(State::PhaseRecord.new(phase.name, status.json_name, Time.utc, fingerprint))
          true
        end
      end

      # Applies one change to the state document and writes it out at once.
      # The block answers whether it changed anything, so a no-op costs no
      # write.
      private def change(& : State::Document -> Bool) : Nil
        return unless recording?
        state = document
        return unless state
        return unless yield state

        save(state)
      end

      # A run that installed everything correctly is not failed because the
      # bookkeeping could not be written — but it is said, once per
      # failure, because the next run will redo what this one could not record.
      private def save(state : State::Document) : Nil
        @store.try(&.save(state))
      rescue error : ExecutionError
        # Once: every later write fails the same way, and the message names a
        # temporary file that differs each time.
        return if @save_failed
        @save_failed = true
        @warnings << "State was not saved, so the next run will not know what this one did: #{error.message}"
      end

      private def recording? : Bool
        !@options.read_only? && !@store.nil?
      end

      private def never_settled?(item : StepItem) : Bool
        # A pre-install action belongs to the install it prepares, not to
        # state: see `Traversal#preparation_skip`.
        return true if item.item_type.package_action?

        step = item.step
        return false unless step
        step.rechecked_every_run? || step.repeats_every_apply?
      end

      # The state file, read at most once per run.
      #
      # The flag remembers that the attempt happened, not just that it
      # succeeded: a state file that cannot be read leaves `@document` nil, and
      # guarding on the document alone would send every later caller back to
      # the store to re-read and re-parse the same unreadable file.
      private def document : State::Document?
        return @document if @loaded
        @loaded = true
        store = @store
        return unless store
        @document = store.load(@options.profile_name)
      rescue error : ExecutionError
        @load_error = error.message
        nil
      end
    end
  end
end
