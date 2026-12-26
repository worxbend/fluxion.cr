module Fluxion::Config
  # The `WorkstationProfile` document.
  #
  # `spec.phases[]` becomes the profile's phase DAG and each phase's `steps[]`
  # its steps. `spec.target.os` is informational: it is mapped so validation,
  # state, and reports have a declared target, but host facts and `when` rules
  # decide what actually runs.
  module Manifest
    extend self

    # `fluxion.dev` is the group new profiles should use. `initkit.io` is the
    # name the schema was born under and is accepted for as long as there are
    # profiles that say it; the two mean exactly the same.
    API_VERSIONS = ["fluxion.dev/v1alpha1", "initkit.io/v1alpha1"]
    # The one Fluxion writes: `generate`, `import` and `registry init` used
    # to stamp the older group on every new profile.
    SUPPORTED_API_VERSION = API_VERSIONS.first
    SUPPORTED_KIND        = "WorkstationProfile"
    # A document that patches a profile; see `Composer`.
    OVERLAY_KIND = "ProfileOverlay"

    # `check_target: false` is for validating an overlay this host skips: what
    # it adds is for another machine, so holding it to this profile's target
    # would reject exactly the per-distribution overlay it exists to allow.
    def parse(context : Context, root : Node, path : String, check_target : Bool = true) : Profile
      interpolator = Interpolator.new(context.host, context.diagnostics, context.base_dir)
      document = interpolator.interpolate(root)
      root = Node.root(document)

      # After interpolation, so a variable can supply a value of any shape,
      # and before the parsers, so they can assume the shapes they read.
      context.expect_fields(root, Schema::PROFILE)

      validate_header(context, root)
      name = parse_metadata(context, root)
      spec = root["spec"]

      target = parse_target(context, spec["target"])
      policy = parse_policy(context, spec["policy"])

      parsing = PhaseParsing.new(context, target, check_target)
      phases = parsing.phases(spec["phases"])
      skipped = parsing.skipped
      validate_graph(context, phases)
      RemovalConflicts.check(context, phases)

      sources, skipped_sources = parse_sources(context, spec["sources"], phases.flat_map(&.steps))
      FlatpakScopes.report(context, sources.map(&.step) + phases.flat_map(&.steps))

      Profile.new(
        name,
        target,
        phases,
        policy: policy,
        skipped_plan_entries: skipped + context.skipped_items + skipped_sources,
        source_setups: sources,
        base_dir: context.base_dir,
      )
    end

    private def validate_header(context : Context, root : Node) : Nil
      check_api_version(context, root["apiVersion"])
      check_header(context, root["kind"], "kind", SUPPORTED_KIND)
    end

    def check_api_version(context : Context, node : Node) : Nil
      accepted = API_VERSIONS.map { |version| "'#{version}'" }.join(" or ")
      value = node.string?.try(&.strip)
      if value.nil? || value.empty?
        context.error(node.path.empty? ? "apiVersion" : node.path, "is required and must be #{accepted}")
      elsif !API_VERSIONS.includes?(value)
        context.error(node.path, "must be #{accepted} but was '#{value}'")
      end
    end

    private def check_header(context : Context, node : Node, field : String, expected : String) : Nil
      value = node.string?
      if value.nil? || value.strip.empty?
        context.error(node.path.empty? ? field : node.path, "is required and must be '#{expected}'")
        return
      end
      return if value.strip == expected
      context.error(node.path, "must be '#{expected}' but was '#{value.strip}'")
    end

    private def parse_metadata(context : Context, root : Node) : String
      metadata = root["metadata"]
      unless metadata.present?
        context.error("metadata", "metadata is required")
        return "workstation"
      end

      name = context.optional_string(metadata["name"])
      if name.nil?
        context.error(metadata["name"].path, "must not be blank")
        return "workstation"
      end
      if name.includes?(' ')
        context.error(metadata["name"].path, "must not contain spaces")
      end
      name
    end

    private def parse_target(context : Context, node : Node) : TargetOs
      return inferred_target(context) unless node.present?

      os = node["os"]
      unless os.present?
        context.error(os.path, "spec.target.os is required")
        return TargetOs.new(Distribution::Fedora)
      end

      distribution = Distribution.from_config?(os["distribution"].string?)
      unless distribution
        # The accepted list is derived rather than written out, so adding a
        # distribution cannot leave this hint naming an outdated set.
        accepted = "one of #{Distribution.values.map(&.config_name).join(", ")}"
        if raw = context.optional_string(os["distribution"])
          context.error(os["distribution"].path,
            "unsupported target OS distribution: #{raw.strip}", accepted)
        else
          context.error(os["distribution"].path, "is required", accepted)
        end
        distribution = Distribution::Fedora
      end

      # Debian and Ubuntu identify releases by codename first; everywhere else
      # a release or version number is the useful label.
      release = if distribution.debian? || distribution.ubuntu?
                  context.optional_string(os["codename"]) ||
                    context.optional_string(os["release"]) ||
                    context.optional_string(os["version"])
                else
                  context.optional_string(os["release"]) || context.optional_string(os["version"])
                end

      TargetOs.new(distribution, release)
    end

    # A profile that does not say what it is for is for the machine it is
    # applied on. Only a host Fluxion cannot name leaves nothing to infer.
    private def inferred_target(context : Context) : TargetOs
      distribution = context.host.distribution
      return TargetOs.new(distribution) if distribution

      context.error("spec.target", "spec.target is required",
        "it is inferred from the host when left out, but this host's distribution is not one Fluxion knows")
      TargetOs.new(Distribution::Fedora)
    end

    private def parse_policy(context : Context, node : Node) : Policy
      return Policy.empty unless node.present?

      # Read by the Java implementation and by nothing here. Accepted so that
      # a migrated profile still loads, but not in silence: someone who sets
      # it to keep state with their dotfiles would get a clean validate and
      # the state somewhere else.
      state_path = node["statePath"]
      if state_path.present?
        context.warning(state_path.path, "is ignored: state is kept per profile name under #{Paths.data_root}",
          "remove it; fluxion state path prints the file")
      end

      Policy.new(
        dry_run: context.bool?(node["dryRun"]),
        continue_on_error: context.bool?(node["continueOnError"]),
        require_sudo: context.bool?(node["requireSudo"]),
      )
    end

    # -- phases -------------------------------------------------------------

    # One parse of one profile's phases and steps.
    #
    # Every method below needs the same four collaborators: the context, the
    # target OS, the name registries and the list of skipped entries. They are
    # fields of an object that lives for the length of one parse rather than a
    # convoy threaded through every signature.
    private class PhaseParsing
      # Names are tracked as name => declaring path so a duplicate can point at
      # the first occurrence, which is the one the user has to look at.
      private record Names,
        phases : Hash(String, String) = {} of String => String,
        steps : Hash(String, String) = {} of String => String

      getter skipped

      def initialize(@context : Context, @target : TargetOs, @check_target : Bool = true)
        @names = Names.new
        @skipped = [] of SkippedPlanEntry
      end

      def phases(node : Node) : Array(Phase)
        phases = [] of Phase

        if node.items.empty?
          @context.error(node.path, "at least one phase is required")
          return phases
        end

        node.each_item do |entry|
          phases << parse_phase(entry)
        end

        phases
      end

      private def parse_phase(entry : Node) : Phase
        name = @context.optional_string(entry["name"])
        if name.nil?
          @context.error(entry["name"].path, "must not be blank")
        elsif previous = @names.phases[name]?
          @context.error(entry["name"].path, "duplicates phase '#{name}' first declared at #{@context.written(previous)}")
        else
          @names.phases[name] = entry["name"].path
        end
        label = name || "<unnamed>"

        # A phase whose `when` is unmet contributes no steps, but every one of
        # them is still recorded as skipped: a step that vanishes from `plan`
        # looks like it was never in the profile.
        #
        # Only the host facts are settled here. Whether a guard's commands are
        # on PATH is asked when the phase is about to run, so a phase guarded
        # on a tool an earlier phase installs runs in the same apply.
        condition = ConditionParser.parse(@context, entry["when"])
        unmet = condition.try(&.unmet_host_reason(@context.host)).try { |reason| "when.#{reason}" }
        unmet = DISABLED if @context.bool?(entry["enabled"]) == false

        steps_node = entry["steps"]
        @context.error(steps_node.path, "at least one step is required") if steps_node.items.empty?

        steps = [] of Step
        steps_node.each_item do |step_node|
          step = parse_step(step_node, label, unmet, condition)
          steps << step if step
        end

        # The policy is still parsed when the phase is skipped, so a malformed
        # one is reported, but it is not carried: a phase that ran nothing has
        # nothing for the user to log out of.
        restart_policy = parse_restart_policy(entry["restartPolicy"])
        restart_policy = RestartPolicy::None.new if unmet

        Phase.new(
          label,
          steps,
          depends_on: entry["dependsOn"].string_list,
          restart_policy: restart_policy,
          continue_on_step_error: @context.bool(entry["execution"]["continueOnError"], true),
          description: @context.optional_string(entry["description"]) || "",
          condition: unmet ? nil : condition,
        )
      end

      private def parse_restart_policy(node : Node) : RestartPolicy
        return RestartPolicy::None.new unless node.present?

        type_node = node["type"]
        case type_node.string?.try(&.strip.downcase)
        when "none", nil
          RestartPolicy::None.new
        when "prompt-logout"
          RestartPolicy::PromptLogout.new(
            @context.optional_string(node["message"]) || RestartPolicy::PromptLogout::DEFAULT_MESSAGE)
        when "requires-new-shell"
          RestartPolicy::RequiresNewShell.new(@context.optional_enum(node["shell"], "shell", ShellKind::Zsh))
        else
          @context.error(type_node.path,
            "unsupported restart policy '#{type_node.string?}'",
            "one of #{RestartPolicy::TYPES.join(", ")}")
          RestartPolicy::None.new
        end
      end

      # -- steps ------------------------------------------------------------

      private def parse_step(entry : Node, phase : String, phase_unmet : String?,
                             phase_condition : Condition?) : Step?
        name = @context.optional_string(entry["name"])
        if name.nil?
          @context.error(entry["name"].path, "must not be blank")
        elsif previous = @names.steps[name]?
          # Step names are the handle for `state forget`, `explain --item`, and
          # the TUI selector, so they are unique across the whole profile rather
          # than only within a phase.
          @context.error(entry["name"].path, "duplicates step '#{name}' first declared at #{@context.written(previous)}")
        else
          @names.steps[name] = entry["name"].path
        end
        label = name || "<unnamed>"

        kind = step_kind(entry)
        return unless kind

        # Built before the guards are consulted. A step this host skips is
        # still part of the profile, and `validate` answers "is this profile
        # valid", not "is the part selected on this machine valid" — otherwise
        # the Fedora branch of a profile written on Arch is first checked on
        # the day it is first needed.
        condition = ConditionParser.parse(@context, entry["when"])
        item_skips = @context.skipped_items.size
        step = build_step(entry, kind, label, condition, phase_condition)

        reason = skip_reason(entry, phase, phase_unmet, condition)
        unless reason
          warn_if_foreign(step, entry) if step
          return step
        end

        # The items of a step that is itself skipped are covered by the step's
        # own entry; listing them again would only repeat it.
        @context.skipped_items.truncate(0, item_skips)
        @skipped << SkippedPlanEntry.new(label, kind.id, reason)
        nil
      end

      # What a step or phase switched off with `enabled: false` is skipped
      # for. It is still built and validated first, like one a `when` leaves
      # out: turning a step off must not be a way to hide a mistake in it.
      DISABLED = "disabled (enabled: false)"

      private def skip_reason(entry : Node, phase : String, phase_unmet : String?, condition : Condition?) : String?
        return "phase #{phase} #{phase_unmet}" if phase_unmet
        return DISABLED if @context.bool?(entry["enabled"]) == false
        # Host facts only: the step keeps its guard, and the run asks whether
        # its commands are on PATH when it reaches the step — the step before
        # may be the one that installs them.
        condition.try(&.unmet_host_reason(@context.host)).try { |unmet| "when.#{unmet}" }
      end

      # A selected step that installs with a package manager this host's
      # distribution does not have will fail at run time. It is a warning and
      # not an error because the profile itself is valid — it is this machine
      # that is the wrong one — and `apply` is what refuses to go on.
      private def warn_if_foreign(step : Step, entry : Node) : Nil
        return unless step.foreign_to?(@context.host)
        @context.warning("#{entry.path}.kind",
          "installs with #{step.item_package_manager}, which this host (#{@context.host}) does not use",
          "guard the step with when: {distribution: ...}; apply refuses to run it here")
      end

      private def step_kind(entry : Node) : PlanKinds::Kind?
        node = entry["kind"]
        raw = node.string?
        if raw.nil? || raw.strip.empty?
          @context.error(node.path, raw.nil? ? "is required" : "must not be blank")
          return
        end

        id = raw.strip.downcase
        kind = PlanKinds.find(id)
        unless kind
          # Checked before the did-you-mean, which cannot help with a kind that
          # was removed rather than mistyped.
          if replacement = PlanKinds.retired?(id)
            @context.error(node.path, "step kind '#{raw.strip}' was removed", replacement)
            return
          end

          @context.error(node.path, "unsupported step kind '#{raw.strip}'", PlanKinds.suggestion_for(id))
          return
        end
        kind
      end

      private def build_step(entry : Node, kind : PlanKinds::Kind, name : String,
                             condition : Condition?, phase_condition : Condition?) : Step?
        spec = entry["spec"]
        description = @context.optional_string(entry["description"])
        probe = @context.optional_string(spec["probeCommand"])

        # Control kinds describe an interaction rather than an installation, so
        # they are allowed to carry nothing but a name.
        if kind.category.installer? && !spec.present?
          @context.error(entry.path, "spec is required for step '#{name}'")
          return
        end
        return unless spec_fields_valid?(spec, kind.id)

        continue_on_error = @context.bool?(entry["execution"]["continueOnError"])
        continue_on_error = @context.bool?(spec["continueOnError"]) if continue_on_error.nil?

        step = build_kind_step(spec, kind, name, description, probe)
        return unless step

        validate_package_manager(step, entry, [condition, phase_condition].compact)

        # `execution.continueOnError` overrides whatever the step kind defaults
        # to, so it is applied after construction rather than threaded through
        # every parser.
        step.condition = condition if condition
        step.continue_on_error = continue_on_error unless continue_on_error.nil?
        step
      end

      # Holds the spec to the fields its kind declares. Only a spec of the
      # wrong shape altogether stops the step being built: with unknown keys
      # the rest still parses, and reporting its mistakes in the same run is
      # the point of collecting diagnostics.
      private def spec_fields_valid?(spec : Node, kind : String) : Bool
        return true unless spec.present?
        unless spec.mapping?
          @context.error(spec.path, "must be an object")
          return false
        end
        Schema.step_spec(kind).try { |fields| @context.expect_fields(spec, fields) }
        true
      end

      private def build_kind_step(spec : Node, kind : PlanKinds::Kind, name : String, description : String?, probe : String?) : Step?
        case kind.category
        in PlanKinds::Category::Packages
          StepParser.manifest_packages(@context, spec, kind, name, description, probe)
        in PlanKinds::Category::Apps
          StepParser.manifest_flatpak(@context, spec, name, description, probe)
        in PlanKinds::Category::Sdkman
          StepParser.manifest_sdkman(@context, spec, name, description, probe)
        in PlanKinds::Category::Control
          # `interrupt` is the one control kind with no step type behind it; the
          # rest share the ordinary builders.
          return StepParser.manifest_interrupt(@context, spec, name, description) if kind.id == "interrupt"
          build_by_step_type(spec, kind, name, description, probe)
        in PlanKinds::Category::Installer
          return StepParser.manifest_file_writes(@context, spec, name, description, probe) if kind.id == "file-writes"
          build_by_step_type(spec, kind, name, description, probe)
        end
      end

      private def build_by_step_type(spec : Node, kind : PlanKinds::Kind, name : String, description : String?, probe : String?) : Step?
        type = PlanKinds::STEP_TYPES[kind.id]?
        unless type
          # A kind listed in `PlanKinds::ALL` but missing from `STEP_TYPES` used to
          # return nil here, and the nil was swallowed twice on the way out — so
          # `fluxion kinds` listed the kind, `fluxion validate` reported success,
          # and the step simply vanished from `plan` and `apply` with nothing said.
          # The executor side has always been loud about a missing executor; this
          # matches it.
          @context.error(spec.path, "step kind '#{kind.id}' has no builder registered")
          return
        end
        StepParser.build_kind(@context, spec, type, name, description, probe)
      end

      # A profile that targets Fedora but installs with apt fails late and
      # confusingly. Catching it at parse time costs nothing.
      private def validate_package_manager(step : Step, entry : Node, guards : Array(Condition)) : Nil
        manager = step.item_package_manager
        return unless manager

        # Only the managers a distribution actually ships are worth checking a
        # target against. Cargo and Flatpak own their own trees rather than the
        # distribution's, so no distribution lists them and no target rules them
        # out — which is why asking every step for its manager is safe here even
        # though only the distribution-scoped kinds can ever fail the check.
        return unless Distribution.values.any?(&.package_managers.includes?(manager))

        # A step guarded by a distribution rule is deliberately for a machine
        # other than the declared target — the whole point of one profile that
        # bootstraps several distributions. Checking it against the target would
        # reject the pattern the schema exists to support, and only on the hosts
        # where that branch is actually selected. The guard may sit on the step
        # or on the phase that holds it.
        return if guards.any?(&.narrows_distribution?)
        return unless @check_target

        expected = @target.distribution.package_managers
        return if expected.includes?(manager)

        @context.error("#{entry.path}.kind",
          "package manager #{manager} is not valid for target #{@target.distribution}",
          "expected #{expected.join(" or ")}")
      end
    end

    # Every dependency must name a declared phase, otherwise the execution
    # order is undefined rather than merely surprising.
    private def validate_graph(context : Context, phases : Array(Phase)) : Nil
      names = phases.map(&.name).to_set
      resolvable = true
      phases.each_with_index do |phase, index|
        phase.depends_on.each do |dependency|
          next if names.includes?(dependency)
          resolvable = false
          context.error("spec.phases[#{index}].dependsOn",
            "phase '#{phase.name}' declares dependency on unknown phase '#{dependency}'")
        end
      end

      # A cycle can only be looked for once every name resolves: an unknown
      # dependency leaves `Phase#ordered_phases`' ready set empty too, and would
      # be reported as a cycle it is not. Any other error in the profile is no
      # reason to stay silent about the graph — the point of collecting
      # diagnostics is that one run names every mistake.
      return unless resolvable

      begin
        Profile.new("graph-check", TargetOs.new(Distribution::Fedora), phases).ordered_phases
      rescue error : ConfigError
        context.error("spec.phases", error.message || "cycle in phase dependency graph")
      end
    end

    # -- sources ------------------------------------------------------------

    private record SourceSection, manager : PackageManager, kind : String

    # Each section maps onto the package manager whose entries it configures
    # and the step kind its entries are built as. `rpm` is an alias for `dnf`.
    # `Schema::SOURCES` is derived from this table, so any other section name
    # is rejected as an unknown field rather than silently ignored.
    SOURCE_SECTIONS = {
      "apt"     => SourceSection.new(PackageManager::Apt, "apt-repository"),
      "pacman"  => SourceSection.new(PackageManager::Pacman, "pacman-repository"),
      "dnf"     => SourceSection.new(PackageManager::Dnf, "rpm-repository"),
      "rpm"     => SourceSection.new(PackageManager::Dnf, "rpm-repository"),
      "zypper"  => SourceSection.new(PackageManager::Zypper, "zypper-repository"),
      "flatpak" => SourceSection.new(PackageManager::Flatpak, "flatpak-remote"),
    }

    private def parse_sources(context : Context, node : Node, steps : Array(Step)) : {Array(SourceSetup), Array(SkippedPlanEntry)}
      setups = [] of SourceSetup
      skipped = [] of SkippedPlanEntry
      return {setups, skipped} unless node.present?

      required = required_managers(steps)

      SOURCE_SECTIONS.each do |section, source|
        section_node = node[section]
        next unless section_node.present?

        section_node.each_item do |entry|
          name = context.optional_string(entry["name"])
          if name.nil?
            context.error(entry["name"].path, "is required")
            next
          end

          check_source_kind(context, entry["kind"], source.kind)
          Schema.step_spec(source.kind).try { |fields| context.expect_fields(entry["spec"], fields) }
          # Built whether or not it will be used, for the reason a skipped
          # step is: an entry this host has no use for is still in the profile.
          step = StepParser.build_kind(context, entry["spec"], source.kind, name, nil, nil)

          # A section for a manager no selected entry uses is reported rather
          # than applied: adding a Debian repository on a Fedora host is work
          # the user asked for but the machine cannot use.
          unless required.includes?(source.manager)
            skipped << SkippedPlanEntry.new(name, "#{section}-source",
              "source section #{section} is not relevant to selected host package managers")
            next
          end

          setups << SourceSetup.new(step, source.manager) if step
        end
      end

      {setups, skipped}
    end

    # The section already decides what an entry is; a `kind` that disagrees
    # means the entry was pasted under the wrong one.
    private def check_source_kind(context : Context, node : Node, expected : String) : Nil
      declared = context.optional_string(node)
      return if declared.nil? || declared.strip.downcase == expected
      context.error(node.path, "must be '#{expected}' in this section but was '#{declared.strip}'")
    end

    private def required_managers(steps : Array(Step)) : Set(PackageManager)
      managers = Set(PackageManager).new
      steps.each do |step|
        step.item_package_manager.try { |manager| managers << normalize(manager) }
      end
      managers
    end

    # AUR helpers drive pacman underneath, so a pacman source is relevant to
    # them too.
    private def normalize(manager : PackageManager) : PackageManager
      manager.aur? ? PackageManager::Pacman : manager
    end
  end
end
