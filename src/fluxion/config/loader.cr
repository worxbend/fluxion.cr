module Fluxion::Config
  # Reads a profile off disk and turns it into a `Profile`.
  module Loader
    extend self

    # A profile is a hand-written config file. Anything this large is either a
    # mistake or an attempt to exhaust memory before parsing even starts.
    MAX_CONFIG_BYTES = 8_i64 * 1024 * 1024

    # Loads and validates a profile. Raises `ValidationError` carrying every
    # diagnostic, so the caller can print them all at once.
    def load(path : String, host : HostFacts = HostFacts.new, strict : Bool = false) : Profile
      document = read(path)
      context = Context.new(profile_dir(path), host)
      profile = parse(context, document, path)
      context.diagnostics.raise_if_failed!(strict)
      profile
    end

    # Loads and validates a profile already held in memory.
    def load_string(body : String, base_dir : String, label : String,
                    host : HostFacts = HostFacts.new, strict : Bool = false) : Profile
      if body.bytesize > MAX_CONFIG_BYTES
        refuse(label, "config exceeds maximum size of #{MAX_CONFIG_BYTES} bytes")
      end

      context = Context.new(base_dir, host)
      profile = parse(context, parse_yaml(body, label), label)
      context.diagnostics.raise_if_failed!(strict)
      profile
    end

    # Loads without raising, returning the profile alongside its diagnostics.
    # `validate` and `lint` need the findings even when the profile is usable.
    def load_with_diagnostics(path : String, host : HostFacts = HostFacts.new) : {Profile, Array(Diagnostic)}
      document = read(path)
      context = Context.new(profile_dir(path), host)
      profile = parse(context, document, path)
      {profile, context.diagnostics.diagnostics}
    end

    def parse(context : Context, document : YAML::Any, path : String) : Profile
      root = Node.root(document)
      require_header!(root, path)
      Manifest.parse(context, root, path)
    end

    # The header is checked before parsing rather than collected as a
    # diagnostic, because a document without it is not a profile at all and
    # every field-level complaint that followed would be noise.
    private def require_header!(root : Node, path : String) : Nil
      if root.null?
        refuse(path, "config file is empty")
      end
      unless root.mapping?
        refuse(path, "config root must be a YAML mapping")
      end
      return if root.has_key?("apiVersion") || root.has_key?("kind")

      refuse(path, "missing profile header; expected " \
                   "apiVersion: #{Manifest::SUPPORTED_API_VERSION} with kind: #{Manifest::SUPPORTED_KIND}")
    end

    private def refuse(path : String, reason : String) : NoReturn
      raise ConfigError.new("Failed to load config from #{path}: #{reason}")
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

    # Reads the file with the checks that have to happen before parsing.
    #
    # A symlink is followed — dotfile managers link configs into place, and
    # whoever can plant a link in the user's config directory can as easily
    # replace the file — but what it leads to must still be a regular file: a
    # directory, a FIFO or a device is refused before anything opens it.
    def read(path : String) : YAML::Any
      info = begin
        File.info(path)
      rescue File::NotFoundError
        refuse(path, File.symlink?(path) ? "is a symbolic link to a file that does not exist" : "File does not exist")
      rescue error : File::Error
        refuse(path, error.message.to_s)
      end

      unless info.file?
        refuse(path, "config must be a regular file")
      end
      if info.size > MAX_CONFIG_BYTES
        refuse(path, "config exceeds maximum size of #{MAX_CONFIG_BYTES} bytes")
      end

      content = begin
        File.read(path)
      rescue error : File::Error
        refuse(path, error.message.to_s)
      end

      parse_yaml(content, path)
    end

    # One YAML document per profile. `Document` keeps scalars as written and
    # rejects duplicate keys; see there for why the stock parser is not used.
    private def parse_yaml(content : String, label : String) : YAML::Any
      documents = begin
        Document.parse_all(content)
      rescue error : YAML::ParseException
        refuse(label, "YAML parse error: #{error.message}")
      end

      # The stock parser reads the first document and drops the rest without
      # a word, so a second `---` section would simply never be applied.
      if documents.size > 1
        refuse(label, "contains #{documents.size} YAML documents; a profile is exactly one")
      end
      documents.first? || YAML::Any.new(nil)
    end

    # The default profile location, used when `-c` is not given.
    def default_path : String
      Paths.default_profile
    end
  end
end
