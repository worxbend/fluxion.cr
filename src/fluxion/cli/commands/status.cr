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

  # Commands that report on the host without changing it.
  abstract class ReportingCommand < Command
    @format = Format::Text
    @profile_name : String?
    @exit_code = false

    def register(parser : OptionParser) : Nil
      parser.on("--profile=NAME", "State name [default: the profile's metadata.name]") { |value| @profile_name = value }
      format_option(parser, [Format::Text, Format::Json]) { |value| @format = value }
    end

    # Shared by `status` and `diff`, which answer the same question for a
    # script: is this host what the profile describes?
    protected def exit_code_option(parser : OptionParser) : Nil
      parser.on("--exit-code",
        "Exit #{ExitCode::ChangesPending.value} when the host does not match the profile, 0 when it does") do
        @exit_code = true
      end
    end

    # Without `--exit-code` both commands exit 0 whatever they found, as they
    # always have: printing a difference is not a failure. With it, a
    # difference has a code of its own, the way `git diff --exit-code` does —
    # one a script can tell from "the profile would not load".
    protected def verdict(report : StatusReport) : ExitCode
      return ExitCode::Success unless @exit_code
      in_sync?(report) ? ExitCode::Success : ExitCode::ChangesPending
    end

    # Whether `apply` would find nothing to do.
    #
    # A state-only entry does not count. It is a record of something the
    # profile no longer declares — worth listing, but nothing `apply` would
    # act on, so counting it would leave a machine "out of sync" for good the
    # day a package was dropped from the profile.
    protected def in_sync?(report : StatusReport) : Bool
      report.changes.all?(&.classification.state_only?)
    end

    # The fields every report document opens with, so `status`, `diff`,
    # `plan` and `apply --format json` can be told apart and joined by the
    # same two keys.
    protected def document_header(report : StatusReport)
      {
        "profileName" => report.profile.name,
        "configPath"  => @globals.resolved_config_path,
        "inSync"      => in_sync?(report),
        "summary"     => report.summary,
      }
    end

    protected def build_report : StatusReport
      profile = load_profile
      StatusReport.build(profile, deps.runner,
        report_probes, deps.store, state_name(@profile_name, profile),
        deps.host_facts)
    end

    # A state-only entry stays listed on every run until something is done
    # about it, and nothing said what could be: `apply` leaves the package
    # where it is on purpose.
    protected def state_only_hint(report : StatusReport) : Nil
      return if report.count(StatusReport::Classification::StateOnly).zero?

      puts
      puts Style.dim("State-only entries were applied once and are no longer declared; apply leaves them alone.")
      puts Style.dim("  To remove a package, declare it again with state: absent.")
      puts Style.dim("  To drop the record and keep what is installed: fluxion state forget --item KEY")
    end

    protected def colour_for(classification : StatusReport::Classification, text : String) : String
      case classification
      in .installed?     then Style.green(text)
      in .missing?       then Style.yellow(text)
      in .state_only?    then Style.dim(text)
      in .unknown?       then Style.magenta(text)
      in .version_drift? then Style.cyan(text)
      end
    end

    protected def symbol_for(classification : StatusReport::Classification) : String
      case classification
      in .installed?     then Symbols.success
      in .missing?       then Symbols.pending
      in .state_only?    then Symbols.skipped
      in .unknown?       then Symbols.warning
      in .version_drift? then Symbols.arrow
      end
    end

    protected def entry_json(entry : StatusReport::Entry)
      {
        "step"         => entry.step,
        "key"          => entry.key,
        "displayName"  => entry.display,
        "type"         => entry.type,
        "status"       => entry.classification.label,
        "detail"       => entry.detail,
        "stateVersion" => entry.state_version,
        "liveVersion"  => entry.live_version,
      }
    end
  end

  # `fluxion status` — live status for every configured item.
  class StatusCommand < ReportingCommand
    def name : String
      "status"
    end

    def summary : String
      "Show installation status for every item in a profile"
    end

    def usage : String
      "fluxion status [-c FILE] [--missing|--failed|--summary] [--exit-code] [--format text|json]"
    end

    @summary_only = false
    @filter : StatusReport::Classification?
    @failed = false

    def register(parser : OptionParser) : Nil
      super
      parser.on("--summary", "Print only the aggregate counts") { @summary_only = true }
      parser.on("--missing", "Show only configured items that are missing") do
        @filter = StatusReport::Classification::Missing
      end
      parser.on("--state-only", "Show only state entries the profile no longer declares") do
        @filter = StatusReport::Classification::StateOnly
      end
      parser.on("--version-drift", "Show only items whose live version differs") do
        @filter = StatusReport::Classification::VersionDrift
      end
      parser.on("--failed", "Show missing, unknown, and version-drift items") { @failed = true }
      exit_code_option(parser)
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      report = build_report
      entries = filtered(report)

      case @format
      when .json? then render_json(report, entries)
      else             render_text(report, entries)
      end

      verdict(report)
    end

    # The filters are deliberately not combinable: each answers one question,
    # and intersecting them produces a set nobody asked for.
    private def filtered(report : StatusReport) : Array(StatusReport::Entry)
      if @failed
        wanted = [StatusReport::Classification::Missing,
                  StatusReport::Classification::Unknown,
                  StatusReport::Classification::VersionDrift]
        return report.entries.select { |entry| wanted.includes?(entry.classification) }
      end

      if filter = @filter
        return report.entries.select(&.classification.== filter)
      end

      report.entries
    end

    private def render_text(report : StatusReport, entries : Array(StatusReport::Entry)) : Nil
      puts "Profile: #{Style.bold(report.profile.name)}"
      puts

      unless @summary_only
        if entries.empty?
          puts Style.dim("(no items match)")
        else
          width = Math.min(48, entries.max_of { |entry| "#{entry.step}/#{entry.display}".size })
          entries.each do |entry|
            label = Style.pad(Style.truncate("#{entry.step}/#{entry.display}", width), width)
            puts "#{colour_for(entry.classification, symbol_for(entry.classification))} " \
                 "#{label}  #{colour_for(entry.classification, entry.label)}  " \
                 "#{Style.dim(entry.detail)}"
          end
        end
        puts
      end

      counts = report.summary
      puts "#{Style.bold("Total:")}         #{counts["total"]}"
      puts "#{Style.green("Installed:")}     #{counts["installed"]}"
      puts "#{Style.yellow("Missing:")}       #{counts["missing"]}"
      puts "#{Style.dim("State-only:")}    #{counts["stateOnly"]}"
      puts "#{Style.magenta("Unknown:")}       #{counts["unknown"]}"
      puts "#{Style.cyan("Version drift:")} #{counts["versionDrift"]}"
      state_only_hint(report)
    end

    private def render_json(report : StatusReport, entries : Array(StatusReport::Entry)) : Nil
      # `--summary` promises the aggregate counts and nothing else, so the
      # listing is left out rather than emitted empty. An empty `items` next to
      # a `summary` counting forty-two of them is a document that contradicts
      # itself, and a program reading `items` would believe the wrong half.
      if @summary_only
        puts document_header(report).to_json
        return
      end

      puts document_header(report).merge({"items" => entries.map { |entry| entry_json(entry) }}).to_json
    end
  end

  # `fluxion diff` — what differs from the host, omitting what already matches.
  class DiffCommand < ReportingCommand
    def name : String
      "diff"
    end

    def summary : String
      "Show what would change on this host"
    end

    def usage : String
      "fluxion diff [-c FILE] [--exit-code] [--format text|json]"
    end

    def register(parser : OptionParser) : Nil
      super
      exit_code_option(parser)
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      report = build_report

      case @format
      when .json? then render_json(report)
      else             render_text(report)
      end

      verdict(report)
    end

    private def render_text(report : StatusReport) : Nil
      puts "Diff for profile: #{Style.bold(report.profile.name)}"
      puts

      changes = report.changes
      if changes.empty?
        puts "#{Style.green(Symbols.success)} No changes detected."
        return
      end

      # Grouped by what `apply` would do about it, so the answer to "what
      # will this do" is one block rather than scattered through a list.
      StatusReport::Entry::HEADINGS.each do |heading|
        group = changes.select(&.heading.== heading)
        next if group.empty?

        puts colour_for(group.first.classification, "#{heading}:")
        group.each do |entry|
          puts "  #{Symbols.bullet} #{entry.display} #{Style.dim("(#{entry.type})")}: #{Style.dim(entry.detail)}"
        end
        puts
      end

      # The verdict `--exit-code` gives, said in words: a record of something
      # no longer declared is listed above and is nothing `apply` would act on.
      return unless in_sync?(report)
      puts "#{Style.green(Symbols.success)} Nothing to apply: the host matches the profile."
      state_only_hint(report)
    end

    private def render_json(report : StatusReport) : Nil
      puts document_header(report).merge({"changes" => report.changes.map { |entry| entry_json(entry) }}).to_json
    end
  end

  # `fluxion explain` — why one phase or item would run or skip.
  class ExplainCommand < ReportingCommand
    def name : String
      "explain"
    end

    def summary : String
      "Explain a kind's fields, or why a phase or item would run or skip"
    end

    def usage : String
      "fluxion explain (KIND | TOPIC | --phase NAME | --item KEY) [-c FILE] [--format text|json]"
    end

    def positional_choices : Array(String)
      KindReference.subjects
    end

    @phase : String?
    @item : String?

    def register(parser : OptionParser) : Nil
      super
      parser.on("--phase=NAME", "Phase to explain") { |value| @phase = value }
      parser.on("--item=KEY", "Item key or display name to explain") { |value| @item = value }
    end

    def run(arguments : Array(String)) : ExitCode
      subject = parse(arguments).first?

      phase = @phase.presence
      item = @item.presence
      # Each is one question; two at once would be two, and none is none.
      unless [subject, phase, item].count { |value| !value.nil? } == 1
        raise Failure.invalid_input(
          "Say what to explain: a kind or topic (fluxion explain pacman-packages), " \
          "or one of --phase NAME or --item KEY for this profile. " \
          "Topics: #{KindReference::TOPICS.keys.join(", ")}")
      end

      return explain_subject(subject) if subject
      phase ? explain_phase(phase) : explain_item(item.not_nil!)
    end

    # The schema reference for a kind or a part of the profile. Needs no
    # profile: the answer is a property of the build, like `kinds`.
    private def explain_subject(subject : String) : ExitCode
      name = subject.strip.downcase
      reference = KindReference.for(name)
      unless reference
        hint = Levenshtein.find(name, KindReference.subjects).try { |match| " Did you mean '#{match}'?" }
        raise Failure.invalid_input(
          "Nothing to explain under '#{subject}'.#{hint} Kinds: fluxion kinds. " \
          "Topics: #{KindReference::TOPICS.keys.join(", ")}")
      end

      if @format.json?
        puts({"subject" => name, "reference" => reference}.to_json)
      else
        puts reference
      end
      ExitCode::Success
    end

    private def explain_phase(name : String) : ExitCode
      profile = load_profile
      phase = profile.phase?(name)
      unless phase
        raise Failure.invalid_input(
          "Unknown phase '#{name}'. Valid phases: #{profile.phases.map(&.name).join(", ")}")
      end

      if @format.json?
        puts({
          "kind"                => "phase",
          "name"                => phase.name,
          "dependsOn"           => phase.depends_on,
          "restartEffect"       => phase.restart_policy.json_name,
          "continueOnStepError" => phase.continue_on_step_error?,
          "steps"               => phase.steps.map { |step| {"name" => step.name, "type" => step.kind, "items" => step.items.size} },
        }.to_json)
        return ExitCode::Success
      end

      puts "#{Style.bold("Phase:")} #{Style.bold(phase.name)}"
      puts "#{Style.dim("Depends on:")}   #{phase.depends_on.empty? ? "(none)" : phase.depends_on.join(", ")}"
      puts "#{Style.dim("Restart:")}      #{phase.restart_policy}"
      puts "#{Style.dim("On failure:")}   #{phase.continue_on_step_error? ? "continue" : "stop and block dependents"}"
      puts
      puts Style.bold("Steps:")
      phase.steps.each do |step|
        puts "  #{Style.cyan(step.name)} #{Style.dim("(#{step.kind})")} — #{step.summary}"
      end
      ExitCode::Success
    end

    private def explain_item(key : String) : ExitCode
      report = build_report
      # Matching on either the key or the display name is what lets a user
      # paste whichever one the previous command printed.
      entry = report.entries.find { |candidate| candidate.key == key || candidate.display == key }
      unless entry
        raise Failure.invalid_input("Unknown item '#{key}'")
      end

      profile = report.profile
      phase = profile.phases.find { |candidate| candidate.steps.any?(&.name.== entry.step) }
      # JSON keeps `phase` null when there is no phase: a null is a value a
      # program can test, whereas a parenthesised label is prose.
      if @format.json?
        puts(entry_json(entry).merge({"phase" => phase.try(&.name)}).to_json)
        return ExitCode::Success
      end

      # A source setup belongs to no phase — it runs before all of them — so
      # the text view names where the item came from rather than calling it
      # "(unknown)".
      origin = phase.try(&.name) ||
               (profile.source_setups.any?(&.name.== entry.step) ? "(source setup)" : "(unknown)")

      puts "#{Style.bold("Item:")} #{Style.bold(entry.display)}"
      puts "#{Style.dim("Phase:")}  #{origin}"
      puts "#{Style.dim("Step:")}   #{entry.step}"
      puts "#{Style.dim("Type:")}   #{entry.type}"
      puts "#{Style.dim("Status:")} #{colour_for(entry.classification, entry.classification.label)}"
      puts "#{Style.dim("Reason:")} #{entry.detail}"
      ExitCode::Success
    end
  end
end
