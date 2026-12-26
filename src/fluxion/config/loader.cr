module Fluxion::Config
  # What a profile was loaded as: the profile, every diagnostic, and how it
  # was put together.
  record Loaded, profile : Profile, diagnostics : Array(Diagnostic), composition : Composition

  # Reads a profile off disk and turns it into a `Profile`.
  #
  # Three stages, each in its own file: `Sources` reads the files, `Composer`
  # merges their documents into one, `Manifest` validates that one and builds
  # the profile. A profile that is a single plain file passes through the
  # first two untouched.
  module Loader
    extend self

    MAX_CONFIG_BYTES = Sources::MAX_CONFIG_BYTES

    # Loads and validates a profile. Raises `ValidationError` carrying every
    # diagnostic, so the caller can print them all at once.
    def load(path : String, host : HostFacts = HostFacts.new, strict : Bool = false) : Profile
      load([path], host, strict)
    end

    # Loads one profile from several `-c` arguments, each a file or a
    # directory.
    def load(paths : Array(String), host : HostFacts = HostFacts.new, strict : Bool = false) : Profile
      checked(load_composed(paths, host), strict)
    end

    # Loads and validates a profile already held in memory.
    def load_string(body : String, base_dir : String, label : String,
                    host : HostFacts = HostFacts.new, strict : Bool = false) : Profile
      checked(assemble(Sources.parse(body, label, base_dir), Sources.new, host), strict)
    end

    # Loads without raising, returning the profile alongside its diagnostics.
    # `validate` and `lint` need the findings even when the profile is usable.
    def load_with_diagnostics(path : String, host : HostFacts = HostFacts.new) : {Profile, Array(Diagnostic)}
      load_with_diagnostics([path], host)
    end

    def load_with_diagnostics(paths : Array(String), host : HostFacts = HostFacts.new) : {Profile, Array(Diagnostic)}
      loaded = load_composed(paths, host)
      {loaded.profile, loaded.diagnostics}
    end

    # Everything `load` knows, for the commands that show how a profile was
    # composed.
    def load_composed(paths : Array(String), host : HostFacts = HostFacts.new) : Loaded
      reader = Sources.new
      assemble(reader.collect(paths), reader, host)
    end

    # A single document that is already parsed. The diagnostics land in
    # `context`, as they always have for callers that hold one.
    def parse(context : Context, document : YAML::Any, path : String) : Profile
      sources = [Source.new(path, context.base_dir, document)]
      build(context, Composer.new(context.host, sources).compose, path)
    end

    # The one document in the file at `path`.
    def read(path : String) : YAML::Any
      sources = Sources.new.read(path)
      return sources.first.document if sources.size == 1
      Sources.refuse(path, "holds #{sources.size} YAML documents; load it with Loader.load")
    end

    private def checked(loaded : Loaded, strict : Bool) : Profile
      failed = loaded.diagnostics.any? { |diagnostic| diagnostic.error? || (strict && diagnostic.warning?) }
      raise ValidationError.new(loaded.diagnostics) if failed
      loaded.profile
    end

    private def assemble(sources : Array(Source), reader : Sources, host : HostFacts) : Loaded
      composer = Composer.new(host, sources, reader)
      composition = composer.compose
      context = Context.new(composition.base_dir, host)
      profile = build(context, composition, sources.first.label)

      diagnostics = context.diagnostics.diagnostics
      diagnostics.concat(skipped_overlay_errors(composer, composition, host)) if diagnostics.none?(&.error?)
      Loaded.new(profile, diagnostics, composition)
    end

    # Parses the composed document. The parser reports against that document,
    # so what it found is moved back to where each piece was written.
    private def build(context : Context, composition : Composition, label : String, check_target : Bool = true) : Profile
      found = context.diagnostics.diagnostics
      found.concat(composition.diagnostics)
      parsed_from = found.size

      context.origins = composition.origins
      context.skipped_items.concat(composition.skipped)
      profile = Manifest.parse(context, Node.root(composition.document), label, check_target)

      (parsed_from...found.size).each { |index| found[index] = composition.origins.locate(found[index]) }
      profile
    end

    # An overlay this host leaves out is still part of the profile, and the
    # machine it is for should not be where its mistakes are first seen. Each
    # is merged into a throwaway copy and parsed; only what that adds to an
    # otherwise valid profile is reported, so the errors are the overlay's.
    #
    # Merged twice, in different company, and an error counts when both
    # trials find it. Laid over the overlays this host selects, an overlay
    # for another host is tried in company it never keeps: `gpu-nvidia.yaml`
    # on top of `gpu-amd.yaml`, each adding a step the other also adds, was a
    # clash on every machine though no machine merges both. Laid over the
    # unguarded ones alone, it misses whatever a guarded sibling gives it to
    # patch. A mistake of its own is there in any company.
    private def skipped_overlay_errors(composer : Composer, composition : Composition, host : HostFacts) : Array(Diagnostic)
      composition.members.select(&.skipped).flat_map do |member|
        alone = trial_errors(composer, member, host, Composer::Company::Unguarded)
        next alone if alone.empty?

        together = trial_errors(composer, member, host, Composer::Company::Every)
        alone.select { |found| together.any? { |other| other.path == found.path && other.message == found.message } }
          .map { |found| explain_skipped(found, member) }
      end
    end

    private def trial_errors(composer : Composer, member : Composition::Member, host : HostFacts,
                             company : Composer::Company) : Array(Diagnostic)
      trial = composer.compose(forced: member.name, company: company)
      context = Context.new(trial.base_dir, host)
      build(context, trial, member.label, check_target: false)
      context.diagnostics.errors
    end

    private def explain_skipped(found : Diagnostic, member : Composition::Member) : Diagnostic
      note = "found in overlay '#{member.name}', which this host skips (#{member.skipped})"
      Diagnostic.new(found.severity, found.path, found.message, [found.hint, note].compact.join("; "), found.rule,
        found.line, found.column)
    end

    # The directory relative paths in the profile resolve against: the one
    # holding the real file. A profile symlinked into `~/.config/fluxion` from
    # a dotfiles checkout refers to the scripts beside it in that checkout,
    # not to whatever sits next to the link.
    def profile_dir(path : String) : String
      File.dirname(File.realpath(path))
    rescue File::Error
      File.dirname(File.expand_path(path))
    end

    # The default profile location, used when `-c` is not given.
    def default_path : String
      Paths.default_profile
    end
  end
end
