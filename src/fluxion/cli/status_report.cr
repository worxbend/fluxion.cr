module Fluxion::CLI
  # Compares what a profile declares against what the host and state say.
  #
  # `status`, `diff`, and `explain` are three views of this one computation, so
  # they can never disagree about whether something is installed.
  class StatusReport
    enum Classification
      # Declared, and present.
      Installed
      # Declared, and absent.
      Missing
      # Recorded by a previous run but no longer declared.
      StateOnly
      # The probe could not answer. Distinct from Missing on purpose: absence
      # of evidence is not evidence of absence, and reinstalling on that basis
      # would be wrong.
      Unknown
      # State and the live probe disagree about the version.
      VersionDrift

      def label : String
        case self
        in .installed?     then "installed"
        in .missing?       then "missing"
        in .state_only?    then "state-only"
        in .unknown?       then "unknown"
        in .version_drift? then "version-drift"
        end
      end

      def title : String
        case self
        in .installed?     then "Already applied"
        in .missing?       then "Would apply"
        in .state_only?    then "Only in state"
        in .unknown?       then "Needs review"
        in .version_drift? then "Version drift"
        end
      end

      # Whether this classification represents work still to do.
      def change? : Bool
        !installed?
      end
    end

    record Entry,
      step : String,
      key : String,
      display : String,
      type : String,
      classification : Classification,
      detail : String,
      state_version : String?,
      live_version : String? do
      REMOVAL = ItemType::PackageRemoval.json_name
      CHECK   = ItemType::Assert.json_name

      # What a person reads next to the item. The classification is the
      # machine's word and stays one of five; but "missing" beside a package
      # that is to be removed, and is very much there, says the opposite of
      # what was found.
      def label : String
        return classification.label unless classification.installed? || classification.missing?

        case type
        when REMOVAL then classification.installed? ? "absent" : "to remove"
        when CHECK   then classification.installed? ? "passing" : "failing"
        else              classification.label
        end
      end

      # Every heading `diff` prints, in the order it prints them.
      HEADINGS = ["Would apply", "Would remove", "Failing checks", "Only in state", "Needs review", "Version drift"]

      # The heading `diff` lists it under. `apply` carries out most of what
      # is missing, removes a package declared absent, and can do nothing
      # about a check that fails — three different things to be told is
      # coming, and "Would install: remove tree" was the opposite of one.
      def heading : String
        return classification.title unless classification.missing?

        case type
        when REMOVAL then "Would remove"
        when CHECK   then "Failing checks"
        else              classification.title
        end
      end
    end

    getter profile : Profile
    getter entries : Array(Entry)

    def initialize(@profile : Profile, @entries : Array(Entry))
    end

    def self.build(profile : Profile, runner : Executor::ShellRunner,
                   probes : Executor::ProbeRegistry, store : State::Store,
                   profile_name : String, host : HostFacts = Host.facts) : self
      # A state file that cannot be read is reported rather than replaced with
      # an empty document: the store raises only for reasons that matter — the
      # file is not a regular file, another account can write to it, its JSON
      # is unreadable, or a newer Fluxion wrote it — and a report that quietly
      # dropped half its inputs would say "state-only: 0" while meaning
      # "state: unknown". A profile with no state file yet is not one of those
      # reasons: `State::Store#load` returns an empty document for it.
      document = store.load(profile_name)

      registry = Executor::ExecutorRegistry.default

      # Gathered first so the whole sweep can be probed at once. Declaration
      # order is preserved through both the sweep and the zip below, so the
      # report reads in the order the profile is written.
      items = [] of StepItem
      seen = Set(String).new
      declared_steps(profile).each do |step|
        executor = registry.for(step)
        next unless executor
        executor.items(step).each do |item|
          seen << identity(item.step_name, item.key, item.item_type.json_name)
          # Declared, but not for this host as it stands: `apply` would skip
          # it, so it is neither missing nor a change.
          items << item if applies?(profile, step, host, runner)
        end
      end

      statuses = Executor::ProbeSweep.probe_all(items, probes, runner)

      entries = [] of Entry
      items.each_with_index do |item, index|
        entries << classify(item, statuses[index], document, probes.probeable?(item))
      end

      # Anything state remembers that the profile no longer declares. Worth
      # surfacing: it is usually a package someone removed from the profile but
      # not from the machine.
      document.items.each do |record|
        next if seen.includes?(identity(record.step, record.item_key, record.item_type))
        entries << Entry.new(record.step, record.item_key, record.item_key, record.item_type,
          Classification::StateOnly, "recorded #{record.completed_at.to_s("%Y-%m-%d")} but no longer declared",
          record.version, nil)
      end

      new(profile, entries)
    end

    # Everything the orchestrator would carry out, in the order it does so:
    # the source setups first, because the repositories and remotes they add
    # are what the packages after them install from (see
    # `Executor::Orchestrator#source_setups_succeeded?`), then the steps of
    # every phase.
    #
    # Sweeping `profile.steps` alone left every repository and Flatpak remote
    # out of the report — those live in `profile.source_setups`, not in any
    # phase — and a previous run's record of one was then reported as
    # "no longer declared" even though `spec.sources` still declares it.
    private def self.declared_steps(profile : Profile) : Array(Step)
      profile.source_setups.map(&.step) + profile.steps
    end

    # Whether the step's `when` guard, and its phase's, hold right now — asked
    # the way the orchestrator asks when it reaches the step, commands on PATH
    # included.
    private def self.applies?(profile : Profile, step : Step, host : HostFacts,
                              runner : Executor::ShellRunner) : Bool
      phase = profile.phases.find(&.steps.includes?(step))
      [phase.try(&.condition), step.condition].compact.all? do |condition|
        condition.matches?(host) { |command| runner.command_exists?(command) }
      end
    end

    private def self.identity(step : String, key : String, type : String) : String
      # A NUL separator, because a step name may contain a space or a
      # slash but never this.
      "#{step}\u0000#{key}\u0000#{type}"
    end

    private def self.classify(item : StepItem, status : InstallationStatus,
                              document : State::Document, probeable : Bool) : Entry
      recorded = document.find(item.step_name, item.key, item.item_type.json_name)

      classification, detail, live = probeable ? probed(status, item, document) : unprobed(item, document)

      # `apply` runs an item recorded under content that has since changed
      # before it asks any probe (`Traversal#decide_skip`): the binaries an
      # older binstaller config installed satisfy the probe, and are not what
      # the profile now asks for. Reporting on the probe alone called such a
      # profile in sync while `apply` was about to change the machine.
      if outdated?(item, recorded)
        classification = Classification::Missing
        detail = "declared content changed since it was applied"
        live = nil
      end

      # An assert is a check, not something installed, so its detail says
      # which way the check went — and, when it fails, what the profile says
      # to do about it, which is the one thing worth reading next to it.
      if assert = item.step.as?(AssertStep)
        detail = "check passes" if classification.installed?
        detail = "check fails: #{assert.message}" if classification.missing?
      end

      # For a package declared absent, "installed" would say the opposite of
      # what was found: the declared state holding means it is not there.
      if item.item_type.package_removal?
        detail = "absent" if classification.installed?
        detail = "still installed" if classification.missing?
      end

      # A recorded version that no longer matches the live one is drift: the
      # thing is installed, but not the thing state believes.
      if classification.installed? && recorded && live && recorded.version && recorded.version != live
        classification = Classification::VersionDrift
        detail = "state has #{recorded.version}, host has #{live}"
      end

      Entry.new(item.step_name, item.key, item.display_name, item.item_type.json_name,
        classification, detail, recorded.try(&.version), live)
    end

    # The rule of `Executor::Orchestrator::Recorder#outdated?`, with the two
    # kinds of item `decide_skip` settles before it gets that far.
    private def self.outdated?(item : StepItem, recorded : State::ItemRecord?) : Bool
      step = item.step
      return false unless step && recorded
      return false if item.item_type.package_action? || step.repeats_every_apply?

      # The item's own digest, which is what a run records: the step-wide one
      # differs from it for every kind that lists independent items.
      expected = item.content_digest
      !expected.nil? && recorded.checksum != expected
    end

    # The three outcomes a probe can report: where the host can be asked, the
    # host is the whole answer and what state remembers is only compared
    # against it, never used to assert that something is installed.
    #
    # One exception, the same one `apply` makes: a probe that only root could
    # have answered. A report never goes near sudo, so there the record of
    # having applied the item for the same input answers, and says that it is
    # the record speaking.
    private def self.probed(status : InstallationStatus, item : StepItem,
                            document : State::Document) : {Classification, String, String?}
      case status
      when InstallationStatus::InstalledByProbe
        {Classification::Installed, status.to_s, status.detected_version}
      when InstallationStatus::Unknown
        if State.answers_for?(status) && (record = document.applied(item))
          return {Classification::Installed,
                  "applied #{record.completed_at.to_s("%Y-%m-%d")} (from state: #{status.reason})", nil}
        end
        {Classification::Unknown, status.reason, nil}
      else
        # `to_s`, not a literal: a probe that found the item present but
        # drifted says how, and that is the line the user acts on.
        {Classification::Missing, status.to_s, nil}
      end
    end

    # An item nothing can probe, answered the way `apply` decides it: applied
    # if state records it for the same content, to be applied otherwise.
    #
    # These used to be `unknown` for ever — "no probe registered" — so a
    # profile with one plain `commands` step could never be reported as
    # converged, however many times it had been applied, and `diff` listed
    # the command as a change `apply` was not going to make.
    private def self.unprobed(item : StepItem, document : State::Document) : {Classification, String, String?}
      step = item.step
      if step && step.repeats_every_apply?
        return {Classification::Installed, "runs on every apply", nil}
      end
      if item.item_type.package_action?
        return {Classification::Installed, "runs when this step installs a package", nil}
      end

      if record = document.applied(item)
        return {Classification::Installed,
                "applied #{record.completed_at.to_s("%Y-%m-%d")} (no probe; from state)", nil}
      end

      {Classification::Missing, "not applied yet (no probe; runs once)", nil}
    end

    def count(classification : Classification) : Int32
      @entries.count(&.classification.== classification)
    end

    def changes : Array(Entry)
      @entries.select(&.classification.change?)
    end

    def summary : Hash(String, Int32)
      {
        "total"        => @entries.size,
        "installed"    => count(Classification::Installed),
        "missing"      => count(Classification::Missing),
        "stateOnly"    => count(Classification::StateOnly),
        "unknown"      => count(Classification::Unknown),
        "versionDrift" => count(Classification::VersionDrift),
      }
    end
  end
end
