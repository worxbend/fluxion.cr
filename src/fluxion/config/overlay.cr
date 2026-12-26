module Fluxion::Config
  # Merges one `ProfileOverlay` into a profile document.
  #
  # One rule, applied to the whole of `spec`:
  #
  # * objects merge key by key;
  # * lists append — an overlay adds packages, it does not restate them;
  # * a scalar replaces what was there, and `null` removes the key;
  # * `phases` and a phase's `steps` are matched by `name`: a name the profile
  #   has is patched by the rule above, a new name is appended.
  #
  # There is no way to delete one element of a list. Turning a step off is
  # `enabled: false`; replacing its list is turning it off and declaring
  # another.
  class Overlay
    def initialize(@origins : Origins, @diagnostics : DiagnosticCollector)
    end

    # `profile` with the `spec` of `overlay` merged in. Both are expanded
    # documents; `document` is the overlay's, for recording where things came
    # from and for reporting what cannot be merged.
    def merge(profile : YAML::Any, overlay : Origins::Document) : YAML::Any
      root = profile.as_h?
      patch = Tree.child(overlay.expansion.document, "spec").try(&.as_h?)
      return profile unless root && patch

      spec = Tree.child(profile, "spec").try(&.as_h?) || Tree::Mapping.new
      merged = Patch.new(@origins, @diagnostics, overlay).spec(spec, patch)
      YAML::Any.new(Tree.with(root, "spec", YAML::Any.new(merged)))
    end

    # One overlay being merged. Paths come in pairs throughout: where a value
    # lands in the merged document, and where the overlay wrote it.
    private class Patch
      # Read by the composer, not merged: the guard decides whether the
      # overlay applies at all, and includes are followed from the profile.
      UNMERGED = %w[when include]

      def initialize(@origins : Origins, @diagnostics : DiagnosticCollector, @overlay : Origins::Document)
      end

      def spec(base : Tree::Mapping, patch : Tree::Mapping) : Tree::Mapping
        merged = base.dup
        patch.each do |key, value|
          name = key.as_s? || key.to_s
          next if UNMERGED.includes?(name)
          path = Node.child_path("spec", name)
          set(merged, key, name == "phases" ? phases(base[key]?, value) : values(base[key]?, value, path, path))
        end
        merged
      end

      # -- the general rule -------------------------------------------------

      private def values(base : YAML::Any?, patch : YAML::Any, merged_path : String, patch_path : String) : YAML::Any?
        return if patch.raw.nil?
        # A key the profile wrote with no value is a key it does not have.
        base = nil if base.try(&.raw.nil?)

        base_map = base.try(&.as_h?)
        patch_map = patch.as_h?
        return mappings(base_map, patch_map, merged_path, patch_path) if base_map && patch_map
        return lists(base, patch, merged_path, patch_path) if base && (base.as_a? || patch.as_a?) && !base_map && !patch_map

        @origins.record(merged_path, @overlay, patch_path)
        patch
      end

      private def mappings(base : Tree::Mapping, patch : Tree::Mapping, merged_path : String, patch_path : String) : YAML::Any
        merged = base.dup
        patch.each do |key, value|
          name = key.as_s? || key.to_s
          set(merged, key,
            values(base[key]?, value, Node.child_path(merged_path, name), Node.child_path(patch_path, name)))
        end
        YAML::Any.new(merged)
      end

      # A field that takes a scalar or a list (`dependsOn: base`) appends
      # either way round, so a scalar on one side is a list of one.
      private def lists(base : YAML::Any, patch : YAML::Any, merged_path : String, patch_path : String) : YAML::Any
        existing = base.as_a? || [base]
        if added = patch.as_a?
          added.each_index do |index|
            @origins.record("#{merged_path}[#{existing.size + index}]", @overlay, "#{patch_path}[#{index}]")
          end
        else
          @origins.record("#{merged_path}[#{existing.size}]", @overlay, patch_path)
        end
        Tree.list(existing + (added || [patch]))
      end

      private def set(mapping : Tree::Mapping, key : YAML::Any, value : YAML::Any?) : Nil
        value ? (mapping[key] = value) : mapping.delete(key)
      end

      # -- phases and steps, by name ----------------------------------------

      private def phases(base : YAML::Any?, patch : YAML::Any) : YAML::Any
        existing = base.try(&.as_a?) || [] of YAML::Any
        added = patch.as_a?
        return patch unless added

        merged = existing.dup
        added.each_with_index do |phase, index|
          patch_path = "spec.phases[#{index}]"
          position = position_of(merged, phase)
          if position
            merged[position] = phase(merged[position], phase, "spec.phases[#{position}]", patch_path)
          else
            @origins.record("spec.phases[#{merged.size}]", @overlay, patch_path)
            merged << phase
          end
        end
        Tree.list(merged)
      end

      private def phase(base : YAML::Any, patch : YAML::Any, merged_path : String, patch_path : String) : YAML::Any
        merged = base.as_h.dup
        patch.as_h.each do |key, value|
          name = key.as_s? || key.to_s
          next if name == "name"
          paths = {Node.child_path(merged_path, name), Node.child_path(patch_path, name)}
          set(merged, key, name == "steps" ? steps(base, value, *paths) : values(merged[key]?, value, *paths))
        end
        YAML::Any.new(merged)
      end

      private def steps(phase : YAML::Any, patch : YAML::Any, merged_path : String, patch_path : String) : YAML::Any
        added = patch.as_a?
        return patch unless added

        merged = (Tree.child(phase, "steps").try(&.as_a?) || [] of YAML::Any).dup
        added.each_with_index do |step, index|
          from = "#{patch_path}[#{index}]"
          position = position_of(merged, step)
          if position.nil?
            next unless addable?(step, phase, merged, from)
            @origins.record("#{merged_path}[#{merged.size}]", @overlay, from)
            merged << step
          elsif patchable?(merged[position], step, "#{merged_path}[#{position}]", from)
            merged[position] = step(merged[position], step, "#{merged_path}[#{position}]", from)
          end
        end
        Tree.list(merged)
      end

      private def step(base : YAML::Any, patch : YAML::Any, merged_path : String, patch_path : String) : YAML::Any
        merged = base.as_h.dup
        patch.as_h.each do |key, value|
          name = key.as_s? || key.to_s
          next if name.in?("name", "kind")
          set(merged, key,
            values(merged[key]?, value, Node.child_path(merged_path, name), Node.child_path(patch_path, name)))
        end
        YAML::Any.new(merged)
      end

      # The index of the entry `candidate` names, when both are objects with a
      # name. An entry without one is always new; the parser asks for its name.
      private def position_of(entries : Array(YAML::Any), candidate : YAML::Any) : Int32?
        name = Tree.text(Tree.child(candidate, "name"))
        return unless name
        entries.index { |entry| Tree.text(Tree.child(entry, "name")) == name }
      end

      # A step with no kind is a patch, and a patch of a step the phase does
      # not have is a misspelt name, not a new step with a missing kind.
      private def addable?(step : YAML::Any, phase : YAML::Any, siblings : Array(YAML::Any), path : String) : Bool
        name = Tree.text(Tree.child(step, "name"))
        return true if name.nil? || Tree.child(step, "kind")

        names = siblings.compact_map { |sibling| Tree.text(Tree.child(sibling, "name")) }
        close = names.min_by? { |candidate| Levenshtein.distance(name, candidate) }
        hint = if close && Levenshtein.distance(name, close) <= Math.max(2, name.size // 3)
                 "did you mean '#{close}'?"
               else
                 "its steps are: #{names.join(", ")}; a new step needs a kind"
               end
        report(path,
          "patches step '#{name}', which phase '#{Tree.text(Tree.child(phase, "name"))}' does not declare", hint)
        false
      end

      # An error about `path` of the overlay, named and placed as written.
      private def report(path : String, message : String, hint : String) : Nil
        @diagnostics << @overlay.written(Diagnostic.error(path, message, hint))
      end

      private def patchable?(base : YAML::Any, patch : YAML::Any, merged_path : String, path : String) : Bool
        name = Tree.text(Tree.child(patch, "name")).to_s
        declared_in = @origins.label_of(merged_path).try { |label| " (#{label})" }

        # Landing on an existing step by a made-up name would merge two lists
        # the author never said belong together, and quietly move this step's
        # `when` onto the other one.
        if @overlay.expansion.generated_names.includes?(name)
          report(path,
            "has no name and would be called '#{name}', which is already a step#{declared_in}",
            "name it to add a step, or write 'name: #{name}' to extend that one")
          return false
        end

        kind = Tree.text(Tree.child(patch, "kind")).try(&.downcase)
        existing = Tree.text(Tree.child(base, "kind")).try(&.downcase)
        return true if kind.nil? || kind == existing

        report(path,
          "declares step '#{name}' as #{kind}, but it is #{existing || "of no kind"}#{declared_in}",
          "an overlay patches a step, it cannot change its kind; give the new step another name")
        false
      end
    end
  end
end
