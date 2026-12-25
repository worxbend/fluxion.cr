module Fluxion::Config
  # The compact forms a profile may be written in, and their expansion into
  # the one form the parser reads.
  #
  # Three shorthands, all purely textual — nothing here looks at the host:
  #
  # * `spec.steps` is a phase named `default`, for a profile that has no use
  #   for phases;
  # * a step may name its kind as a key: `- pacman-packages: [git, zsh]` is
  #   `kind: pacman-packages` with `spec: {packages: [git, zsh]}`. A list (or
  #   a single scalar) goes to the kind's list field, an object is the spec;
  # * a step without a `name` is named `<phase>-<kind>`.
  #
  # Expansion runs on each document before overlays are merged and before
  # interpolation, so everything downstream — merging by step name, the
  # shell-expression rules, the strict field check — sees one shape. `fluxion
  # render` prints the result.
  module Sugar
    extend self

    IMPLICIT_PHASE = "default"

    # The field a list written straight under a kind key belongs to. A kind
    # that is absent has no list at its centre (`system-setting`) or needs a
    # second field to mean anything (`tool-packages` and its `backend`), and
    # takes an object.
    LIST_FIELDS = {
      "apt-packages"     => "packages",
      "aur-packages"     => "packages",
      "cargo-packages"   => "packages",
      "dnf-packages"     => "packages",
      "pacman-packages"  => "packages",
      "zypper-packages"  => "packages",
      "sdkman-packages"  => "packages",
      "flatpak-packages" => "apps",
      "commands"         => "commands",
      "shell-scripts"    => "scripts",
      "file-writes"      => "files",
      "systemd-unit"     => "units",
      "user-groups"      => "groups",
      "git-repo"         => "repos",
      "gpg-key"          => "keys",
    }

    # A document in the parser's form, and what was done to get it there.
    #
    # `generated_names` are the step names expansion made up: an overlay may
    # not patch a step by landing on such a name by accident. `implicit_phase`
    # says `spec.phases[0]` was written as `spec.steps`, which is what a
    # diagnostic has to say to point at the right place in the file.
    record Expansion, document : YAML::Any, generated_names : Set(String), implicit_phase : Bool do
      EXPANDED_PHASE = /\Aspec\.phases\[(\d+)\](.*)\z/m

      # Where `path`, a location in the expanded document, was written. Only
      # the implicit phase moves anything: `spec.phases[0].steps[2]` was
      # `spec.steps[2]`, and every later phase sits one index further on.
      def written_path(path : String) : String
        match = path.match(EXPANDED_PHASE) if implicit_phase
        return path unless match

        index = match[1].to_i
        return "spec.phases[#{index - 1}]#{match[2]}" unless index.zero?
        match[2].starts_with?(".steps") ? "spec#{match[2]}" : "spec.steps"
      end
    end

    def expand(document : YAML::Any, diagnostics : DiagnosticCollector) : Expansion
      Expander.new(diagnostics).expand(document)
    end

    # One expansion of one document. A class so the diagnostics and the list
    # of generated names do not have to be threaded through every call.
    private class Expander
      def initialize(@diagnostics : DiagnosticCollector)
        @generated = Set(String).new
      end

      def expand(document : YAML::Any) : Expansion
        spec = Tree.child(document, "spec").try(&.as_h?)
        root = document.as_h?
        return Expansion.new(document, @generated, false) unless spec && root

        implicit = spec.has_key?(Tree.key("steps"))
        spec = lift_steps(spec) if implicit
        spec = expand_phases(spec, implicit)
        Expansion.new(YAML::Any.new(Tree.with(root, "spec", YAML::Any.new(spec))), @generated, implicit)
      end

      # `spec.steps` becomes the first phase. A profile that also declares a
      # `default` phase has said the same thing twice in two places, and
      # merging them here would hide which one a step came from.
      private def lift_steps(spec : Tree::Mapping) : Tree::Mapping
        steps = spec[Tree.key("steps")]
        phases = spec[Tree.key("phases")]?.try(&.as_a?) || [] of YAML::Any
        if phases.any? { |phase| Tree.text(Tree.child(phase, "name")) == IMPLICIT_PHASE }
          @diagnostics.error("spec.steps", "is shorthand for a phase named '#{IMPLICIT_PHASE}', " \
                                           "which spec.phases declares as well",
            "move these steps into that phase, or rename it")
        end

        implicit = Tree.mapping({"name" => Tree.key(IMPLICIT_PHASE), "steps" => steps})
        Tree.with(Tree.without(spec, "steps"), "phases", Tree.list([implicit] + phases))
      end

      private def expand_phases(spec : Tree::Mapping, implicit : Bool) : Tree::Mapping
        phases = spec[Tree.key("phases")]?.try(&.as_a?)
        return spec unless phases

        expanded = phases.map_with_index do |phase, index|
          path = implicit && index.zero? ? "spec.steps" : "spec.phases[#{implicit ? index - 1 : index}].steps"
          expand_phase(phase, path)
        end
        Tree.with(spec, "phases", Tree.list(expanded))
      end

      private def expand_phase(phase : YAML::Any, steps_path : String) : YAML::Any
        mapping = phase.as_h?
        steps = Tree.child(phase, "steps").try(&.as_a?)
        return phase unless mapping && steps

        expanded = steps.map_with_index { |step, index| expand_step(step, "#{steps_path}[#{index}]") }
        named = name_steps(expanded, Tree.text(mapping[Tree.key("name")]?), steps_path)
        YAML::Any.new(Tree.with(mapping, "steps", Tree.list(named)))
      end

      # -- the kind key -----------------------------------------------------

      private def expand_step(step : YAML::Any, path : String) : YAML::Any
        mapping = step.as_h?
        return step unless mapping

        kinds = mapping.keys.compact_map(&.as_s?).select { |name| PlanKinds.find(name) }
        return report_unknown_kind(step, mapping, path) if kinds.empty?
        return step unless shorthand_unambiguous?(mapping, kinds, path)

        kind = kinds.first
        spec = shorthand_spec(kind, mapping[Tree.key(kind)], path)
        rewrite(mapping, kind, spec)
      end

      private def shorthand_unambiguous?(mapping : Tree::Mapping, kinds : Array(String), path : String) : Bool
        if kinds.size > 1
          @diagnostics.error(path, "names more than one kind: #{kinds.join(", ")}", "a step is one kind; split it")
          return false
        end
        %w[kind spec].each do |field|
          next unless mapping.has_key?(Tree.key(field))
          @diagnostics.error(path, "has both '#{field}' and the shorthand key '#{kinds.first}'",
            "write either '#{kinds.first}: ...' or kind and spec, not both")
          return false
        end
        true
      end

      # The spec a shorthand value stands for, or nil when the step carries
      # none (`- shell-reload:`).
      private def shorthand_spec(kind : String, value : YAML::Any, path : String) : YAML::Any?
        return if Tree.null?(value)
        return value if value.as_h?

        field = LIST_FIELDS[kind]?
        unless field
          @diagnostics.error("#{Node.child_path(path, kind)}", "must be an object: #{kind} has no list shorthand",
            "write the fields of its spec under '#{kind}:'")
          return
        end
        Tree.mapping({field => value.as_a? ? value : Tree.list([value])})
      end

      # `kind` takes the place the shorthand key had, so the expanded step
      # still reads name, kind, guards, spec.
      private def rewrite(mapping : Tree::Mapping, kind : String, spec : YAML::Any?) : YAML::Any
        rewritten = Tree::Mapping.new
        mapping.each do |name, value|
          if name.as_s? == kind
            rewritten[Tree.key("kind")] = Tree.key(kind)
          else
            rewritten[name] = value
          end
        end
        rewritten[Tree.key("spec")] = spec if spec
        YAML::Any.new(rewritten)
      end

      # A step with no `kind` whose stray key is nearly a kind id was meant as
      # shorthand. Said here, because the field check further on would call it
      # an unknown field and suggest `kind`. Anything else is left alone: an
      # overlay's patch of an existing step has no kind either.
      private def report_unknown_kind(step : YAML::Any, mapping : Tree::Mapping, path : String) : YAML::Any
        return step if mapping.has_key?(Tree.key("kind"))

        stray = mapping.keys.compact_map(&.as_s?).reject { |name| Schema::STEP[name] }
        reported = stray.select do |name|
          hint = PlanKinds.retired?(name) || PlanKinds.suggestion_for(name)
          @diagnostics.error(Node.child_path(path, name), "is not a step kind", hint) if hint
          !hint.nil?
        end
        # Said once: left in place, the strict schema would report the same
        # key again as an unknown field.
        reported.empty? ? step : YAML::Any.new(mapping.reject { |entry, _| reported.includes?(entry.as_s?) })
      end

      # -- names ------------------------------------------------------------

      # Names every step that has a kind and no name `<phase>-<kind>`. Two
      # unnamed steps of one kind in a phase are refused rather than numbered:
      # a name that depends on position changes when a step is inserted above
      # it, and the name is what state and `state forget` hold on to.
      private def name_steps(steps : Array(YAML::Any), phase : String?, steps_path : String) : Array(YAML::Any)
        return steps unless phase
        taken = Set(String).new

        steps.map_with_index do |step, index|
          mapping = step.as_h?
          kind = Tree.text(Tree.child(step, "kind")).try(&.downcase)
          next step unless mapping && kind && Tree.text(mapping[Tree.key("name")]?).nil?

          name = "#{phase}-#{kind}"
          unless taken.add?(name)
            @diagnostics.error("#{steps_path}[#{index}]", "needs a name: phase '#{phase}' already has an unnamed #{kind} step",
              "an unnamed step is called '#{name}', and step names are unique")
            next step
          end
          @generated << name
          YAML::Any.new({Tree.key("name") => Tree.key(name)}.merge(Tree.without(mapping, "name")))
        end
      end
    end
  end
end
