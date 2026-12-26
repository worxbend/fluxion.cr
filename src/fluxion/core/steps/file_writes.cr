module Fluxion
  # One file inside a `file-writes` entry.
  struct FileWriteItem
    getter name : String
    getter destination : String

    # Exactly one of these two.
    getter content : String?
    getter source : String?

    getter owner : String?
    getter group : String?
    getter mode : String?
    getter condition : Condition?

    # Keep the file being replaced as `<destination>.fluxion-bak`.
    getter? backup : Bool

    def initialize(
      @name : String,
      @destination : String,
      @content : String? = nil,
      @source : String? = nil,
      @owner : String? = nil,
      @group : String? = nil,
      @mode : String? = nil,
      @condition : Condition? = nil,
      @backup : Bool = false,
    )
    end

    def item_key : String
      @destination
    end
  end

  # `kind: file-writes` — write files from inline content or a source path.
  class FileWriteStep < Step
    getter files : Array(FileWriteItem)

    def initialize(
      name : String,
      @files : Array(FileWriteItem),
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "file-writes"
    end

    def item_type : ItemType
      ItemType::FileWrite
    end

    def items : Array(ItemRef)
      @files.map { |file| item(file.item_key, "file-write", file.name) }
    end

    # The item key is the destination — where the file lands, not what it should
    # contain — so everything that decides the contents is digested here, or a
    # run that trusts recorded state would skip an item whose inline content
    # was edited.
    #
    # `source` is hashed as the path it names rather than the bytes at that
    # path: reading it here would put IO in a step, which this layer does not
    # do. The bytes are compared where IO belongs — `FileWriteProbe` and the
    # executor both read the source and the destination, so an edited source
    # file is seen by `status` and written by `apply` whatever this digest says.
    def content_digest : String?
      Step.digest_of(@files.flat_map do |file|
        values = ["destination=#{file.destination}"]
        file.content.try { |body| values << "content=#{body}" }
        file.source.try { |path| values << "source=#{path}" }
        file.owner.try { |owner| values << "owner=#{owner}" }
        file.group.try { |group| values << "group=#{group}" }
        file.mode.try { |mode| values << "mode=#{mode}" }
        values
      end)
    end

    # One file: what it should hold and who should own it.
    def item_digest(key : String) : String?
      file = @files.find { |candidate| candidate.item_key == key }
      return unless file

      inputs = [] of String
      file.content.try { |body| inputs << "content=#{body}" }
      file.source.try { |path| inputs << "source=#{path}" }
      file.owner.try { |owner| inputs << "owner=#{owner}" }
      file.group.try { |group| inputs << "group=#{group}" }
      file.mode.try { |mode| inputs << "mode=#{mode}" }
      Step.digest_of(inputs)
    end

    def summary : String
      Text.pluralize(@files.size, "file")
    end
  end
end
