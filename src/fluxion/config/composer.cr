module Fluxion::Config
  # What `Composer` made of the documents it was given: the one document the
  # parser reads, and everything needed to explain it.
  record Composition,
    document : YAML::Any,
    origins : Origins,
    # The directory relative paths resolve against: the profile's own.
    base_dir : String,
    diagnostics : Array(Diagnostic),
    # Overlays and optional includes that were left out, with the reason.
    skipped : Array(SkippedPlanEntry),
    # Every document read, in the order it was applied, for `fluxion render`.
    members : Array(Composition::Member) do
    record Member, label : String, kind : String, name : String, skipped : String? = nil
  end

  # Builds one profile document out of several.
  #
  # The model is the smallest one that covers "a base plus what differs per
  # machine": exactly one `WorkstationProfile`, and any number of
  # `ProfileOverlay` documents that are merged into it by name (`Overlay` has
  # the rule). Overlays come from the profile's `spec.include`, in the order
  # listed, and then from everything else given to `-c`, in the order given.
  # An overlay whose `spec.when` this host does not meet is left out.
  #
  # Everything here happens before interpolation and parsing, so the result
  # is an ordinary single-document profile — which is what `fluxion render`
  # prints and what `Manifest` validates.
  class Composer
    # What reading the documents settled: which one is the profile, and the
    # overlays in the order they apply. Kept so `compose` can be asked more
    # than once without following the includes again.
    private record Reading,
      profile : Source,
      overlays : Array(Source),
      diagnostics : Array(Diagnostic),
      skipped : Array(SkippedPlanEntry)

    @reading : Reading?

    def initialize(@host : HostFacts, @sources : Array(Source), @reader : Sources = Sources.new)
      @diagnostics = DiagnosticCollector.new
      @skipped = [] of SkippedPlanEntry
      @members = [] of Composition::Member
    end

    # Which other overlays a forced one is merged alongside.
    enum Company
      # Those this host selects: the profile as it is here.
      Selected
      # Those with no `when` of their own, which every host has.
      Unguarded
      # Every one, whatever its `when` says.
      Every
    end

    # `forced` names an overlay to merge whatever its `when` says, which is
    # how an overlay this host skips still gets validated. `company` says
    # what it is merged with; see `Loader#skipped_overlay_errors` for why
    # that is asked more than one way.
    def compose(forced : String? = nil, company : Company = Company::Selected) : Composition
      found = reading
      start_over(found)
      profile = found.profile
      alone = found.overlays.empty?
      base = Origins::Document.new(alone ? nil : profile.label, expand(profile, alone), profile.locations)
      origins = Origins.new(base)
      @members << Composition::Member.new(profile.label, profile.kind || "", profile.name || "")

      document = without_include(base.expansion.document)
      found.overlays.each { |overlay| document = apply(document, overlay, origins, forced, company) }
      Composition.new(document, origins, profile.dir, @diagnostics.diagnostics, @skipped, @members)
    end

    private def reading : Reading
      @reading ||= begin
        @sources.each(&.require_header!)
        profile = the_profile(@sources)
        # An included file keeps the place its include gives it, also when a
        # directory given to `-c` holds it and so supplied it first.
        listed = included(profile).uniq(&.label)
        overlays = listed + @sources.select(&.overlay?).reject { |source| listed.any?(&.label.== source.label) }
        reject_duplicates(overlays)
        Reading.new(profile, overlays, @diagnostics.diagnostics.dup, @skipped.dup)
      end
    end

    private def start_over(found : Reading) : Nil
      @diagnostics = DiagnosticCollector.new
      @diagnostics.concat(found.diagnostics)
      @skipped = found.skipped.dup
      @members = [] of Composition::Member
    end

    # -- which document is the profile --------------------------------------

    private def the_profile(sources : Array(Source)) : Source
      # A lone document is the profile whatever it calls itself, so a wrong
      # `kind` in a single file is still reported against the field.
      return sources.first if sources.size == 1 && !sources.first.overlay?

      sources.reject { |source| source.profile? || source.overlay? }.first?.try { |stray| refuse_kind(stray) }
      profiles = sources.select(&.profile?)
      return profiles.first if profiles.size == 1

      listed = ->(found : Array(Source)) { found.map { |source| "'#{source.name}' (#{source.label})" }.join(", ") }
      if profiles.empty?
        refuse("no #{Manifest::SUPPORTED_KIND} among the documents given, only #{Manifest::OVERLAY_KIND} " \
               "#{listed.call(sources)}; an overlay patches a profile and cannot be applied without one")
      end
      refuse("#{profiles.size} #{Manifest::SUPPORTED_KIND} documents: #{listed.call(profiles)}; " \
             "a plan is built from exactly one — make the others kind: #{Manifest::OVERLAY_KIND}")
    end

    private def refuse_kind(source : Source) : NoReturn
      Sources.refuse(source.label, "unsupported kind '#{source.kind}'; " \
                                   "expected #{Manifest::SUPPORTED_KIND} or #{Manifest::OVERLAY_KIND}")
    end

    private def refuse(reason : String) : NoReturn
      raise ConfigError.new("Failed to load config: #{reason}")
    end

    # Two overlays with one name cannot be told apart in a skip reason or a
    # diagnostic, and are far more likely one file reached twice by mistake.
    private def reject_duplicates(overlays : Array(Source)) : Nil
      overlays.group_by(&.name).each do |name, declared|
        next if name.nil? || declared.size == 1
        refuse("#{Manifest::OVERLAY_KIND} '#{name}' is declared #{declared.size} times: " \
               "#{declared.map(&.label).join(", ")}; overlay names are unique")
      end
    end

    # -- spec.include -------------------------------------------------------

    # The overlays the profile pulls in. A path may use the built-in
    # variables and the environment — `./hosts/${host.hostname}.yaml` — but
    # not `spec.vars`, which overlays are themselves allowed to set.
    private def included(profile : Source) : Array(Source)
      declared = Tree.child(Tree.child(profile.document, "spec"), "include")
      return [] of Source if declared.nil? || declared.raw.nil?

      context = Context.new(profile.dir, @host, @diagnostics)
      entries = Node.new(interpolated(declared, profile), "spec.include")
      unless entries.sequence?
        context.error(entries.path, "must be a list of paths")
        return [] of Source
      end
      entries.items.flat_map { |entry| include_entry(context, entry, profile) }
    end

    private def interpolated(declared : YAML::Any, profile : Source) : YAML::Any
      holder = Tree.mapping({
        "metadata" => Tree.child(profile.document, "metadata") || YAML::Any.new(nil),
        "spec"     => Tree.mapping({"include" => declared}),
      })
      resolved = Interpolator.new(@host, @diagnostics, profile.dir).interpolate(Node.root(holder))
      Tree.child(Tree.child(resolved, "spec"), "include") || declared
    end

    private def include_entry(context : Context, entry : Node, profile : Source) : Array(Source)
      context.expect_fields(entry, Schema::INCLUDE)
      raw = context.optional_string(entry.mapping? ? entry["path"] : entry)
      unless raw
        context.error(entry.path, "must be a path, or an object with a path")
        return [] of Source
      end

      path = context.resolve_local(raw.strip)
      return include_sources(path, profile) if File.exists?(path)

      if context.bool(entry["optional"], false)
        @skipped << SkippedPlanEntry.new(raw.strip, "include", "optional file #{path} does not exist")
      else
        context.error(entry.path, "file does not exist: #{path}",
          "write {path: ..., optional: true} for a file only some machines have")
      end
      [] of Source
    end

    private def include_sources(path : String, profile : Source) : Array(Source)
      sources = @reader.documents(path)
      sources.each(&.require_header!)
      sources.reject(&.overlay?).first?.try do |stray|
        Sources.refuse(stray.label, "is included by #{profile.label} and must be a " \
                                    "#{Manifest::OVERLAY_KIND}, but its kind is '#{stray.kind}'")
      end
      sources
    end

    # The merged document is a profile on its own, so the instruction to go
    # and read other files does not belong in it.
    private def without_include(document : YAML::Any) : YAML::Any
      spec = Tree.child(document, "spec").try(&.as_h?)
      root = document.as_h?
      return document unless root && spec && spec.has_key?(Tree.key("include"))
      YAML::Any.new(Tree.with(root, "spec", YAML::Any.new(Tree.without(spec, "include"))))
    end

    # -- one document at a time ---------------------------------------------

    private def expand(source : Source, alone : Bool) : Sugar::Expansion
      found = DiagnosticCollector.new
      expansion = Sugar.expand(source.document, found)
      # Reported against the document as written, so placed in it as is.
      written = Origins::Document.new(alone ? nil : source.label, Sugar::Expansion.new(source.document, Set(String).new, false),
        source.locations)
      found.diagnostics.each { |diagnostic| @diagnostics << written.written(diagnostic) }
      expansion
    end

    private def apply(document : YAML::Any, source : Source, origins : Origins,
                      forced : String?, company : Company) : YAML::Any
      overlay = Origins::Document.new(source.label, expand(source, false), source.locations)
      name = source.name || "<unnamed>"
      reason = check(overlay)
      if forced == name || company.every?
        reason = nil
      elsif company.unguarded? && guarded?(source)
        reason ||= "left out of this trial"
      end

      @members << Composition::Member.new(source.label, Manifest::OVERLAY_KIND, name, reason)
      if reason
        @skipped << SkippedPlanEntry.new(name, "overlay", reason)
        return document
      end
      Overlay.new(origins, @diagnostics).merge(document, overlay)
    end

    private def guarded?(source : Source) : Bool
      guard = Tree.child(Tree.child(source.document, "spec"), "when")
      !guard.nil? && !guard.raw.nil?
    end

    # Validates the parts of an overlay that are not merged — its header and
    # its guard — and returns why this host skips it, if it does.
    private def check(overlay : Origins::Document) : String?
      found = DiagnosticCollector.new
      context = Context.new("", @host, found)
      root = Node.root(overlay.expansion.document)

      context.expect_fields(root, Schema::OVERLAY)
      Manifest.check_api_version(context, root["apiVersion"])
      context.error("metadata.name", "must not be blank") unless context.optional_string(root["metadata"]["name"])
      if root["spec"].has_key?("include")
        context.error("spec.include", "is only read from the #{Manifest::SUPPORTED_KIND}",
          "list this overlay's companions in the profile's spec.include")
      end
      reason = unmet_reason(context, root["spec"]["when"])

      found.diagnostics.each { |diagnostic| @diagnostics << overlay.written(diagnostic) }
      reason
    end

    # An overlay is composition, and composition is settled before anything
    # runs. A guard on a command would be answered for the machine as it was
    # before the first step, which is never what its author meant.
    private def unmet_reason(context : Context, guard : Node) : String?
      condition = ConditionParser.parse(context, guard)
      return unless condition

      if condition.depends_on_path?
        context.error(guard.path, "cannot test for a command: an overlay is selected when the profile is loaded",
          "guard the steps themselves with when: {commands: ...}")
        return
      end
      condition.unmet_reason(@host) { false }.try { |unmet| "when.#{unmet}" }
    end
  end
end
