module Fluxion::Config
  # One YAML document read for a profile.
  #
  # `label` is how diagnostics name it: the path as it was given, with the
  # document's number when its file holds several. `dir` is the directory of
  # the real file, which relative paths inside the document resolve against.
  #
  # `locations` says where in its file each part of the document was written;
  # empty for a document that was built rather than read.
  record Source, label : String, dir : String, document : YAML::Any,
    locations : Document::Locations = Document::Locations.new do
    # Checked before anything is parsed rather than collected as a diagnostic,
    # because a document without a header is not a profile at all and every
    # field-level complaint that followed would be noise.
    def require_header! : Nil
      Sources.refuse(label, "config file is empty") if document.raw.nil?
      mapping = document.as_h?
      Sources.refuse(label, "config root must be a YAML mapping") unless mapping
      return if mapping.has_key?(Tree.key("apiVersion")) || mapping.has_key?(Tree.key("kind"))

      Sources.refuse(label, "missing profile header; expected apiVersion: #{Manifest::API_VERSIONS.first} " \
                            "with kind: #{Manifest::SUPPORTED_KIND} or #{Manifest::OVERLAY_KIND}")
    end

    def kind : String?
      Tree.text(Tree.child(document, "kind"))
    end

    def name : String?
      Tree.text(Tree.child(Tree.child(document, "metadata"), "name"))
    end

    def profile? : Bool
      kind == Manifest::SUPPORTED_KIND
    end

    def overlay? : Bool
      kind == Manifest::OVERLAY_KIND
    end
  end

  # Reads the files a profile is composed from.
  #
  # `-c` may name a file, which may hold several `---` documents, or a
  # directory, which stands for every `*.yaml` and `*.yml` directly inside it
  # in name order. Subdirectories are not entered: that is where the files a
  # profile refers to — scripts, another tool's config, host files pulled in
  # with `spec.include` — can live without being read as profile documents.
  #
  # A file is read once however many ways it is reached, so including a file
  # that the directory already supplied does not declare its overlays twice.
  class Sources
    # A profile is a hand-written config file. Anything this large is either a
    # mistake or an attempt to exhaust memory before parsing even starts.
    MAX_CONFIG_BYTES = 8_i64 * 1024 * 1024

    EXTENSIONS = {".yaml", ".yml"}

    def initialize
      @read = {} of String => Array(Source)
    end

    def self.refuse(path : String, reason : String) : NoReturn
      raise ConfigError.new("Failed to load config from #{path}: #{reason}")
    end

    def collect(paths : Array(String)) : Array(Source)
      paths.flat_map { |path| read(path) }
    end

    # The documents at `path`, a file or a directory. Empty when everything
    # there has been read already.
    def read(path : String) : Array(Source)
      return directory(path) if File.directory?(path)
      real = File.realpath(path) rescue path
      return [] of Source if @read.has_key?(real)
      @read[real] = Sources.parse(content(path), path, File.dirname(real))
    end

    # The documents of the file at `path`, whether or not it has been read
    # before — the same ones, so a caller can tell that it has them already.
    # For `spec.include`, which gives a file its place in the order even when
    # a directory given to `-c` supplied the file first.
    def documents(path : String) : Array(Source)
      real = File.realpath(path) rescue path
      @read[real]? || read(path)
    end

    # Splits `content` into its documents. Public for a profile that is
    # already in memory, such as one fetched from a registry.
    def self.parse(content : String, label : String, dir : String) : Array(Source)
      refuse(label, "config exceeds maximum size of #{MAX_CONFIG_BYTES} bytes") if content.bytesize > MAX_CONFIG_BYTES

      documents = begin
        Document.parse_located(content)
      rescue error : YAML::ParseException
        refuse(label, "YAML parse error: #{error.message}")
      end

      # A `---` with nothing after it is not a document anyone meant. A file
      # with nothing in it at all is kept as one empty document, so that it
      # is refused as empty rather than passed over.
      documents = documents.reject(&.document.raw.nil?)
      return [Source.new(label, dir, YAML::Any.new(nil))] if documents.empty?

      documents.map_with_index do |located, index|
        Source.new(documents.size > 1 ? "#{label}##{index + 1}" : label, dir, located.document, located.locations)
      end
    end

    # Every YAML file must be one of ours. Skipping the ones that are not
    # would mean a profile with a typo in its `kind` is silently left out.
    private def directory(path : String) : Array(Source)
      names = Dir.children(path).select { |name| yaml_file?(path, name) }.sort!
      if names.empty?
        Sources.refuse(path, "the directory holds no *.yaml or *.yml files; subdirectories are not read")
      end
      names.flat_map { |name| read(File.join(path, name)) }
    rescue error : File::Error
      Sources.refuse(path, error.message.to_s)
    end

    private def yaml_file?(directory : String, name : String) : Bool
      return false if name.starts_with?('.')
      EXTENSIONS.includes?(File.extname(name)) && File.file?(File.join(directory, name))
    end

    # Reads the file with the checks that have to happen before parsing.
    #
    # A symlink is followed — dotfile managers link configs into place, and
    # whoever can plant a link in the user's config directory can as easily
    # replace the file — but what it leads to must still be a regular file: a
    # FIFO or a device is refused before anything opens it.
    private def content(path : String) : String
      info = begin
        File.info(path)
      rescue File::NotFoundError
        Sources.refuse(path, File.symlink?(path) ? "is a symbolic link to a file that does not exist" : "File does not exist")
      rescue error : File::Error
        Sources.refuse(path, error.message.to_s)
      end

      Sources.refuse(path, "config must be a regular file or a directory") unless info.file?
      Sources.refuse(path, "config exceeds maximum size of #{MAX_CONFIG_BYTES} bytes") if info.size > MAX_CONFIG_BYTES

      File.read(path)
    rescue error : File::Error
      Sources.refuse(path, error.message.to_s)
    end
  end
end
