require "yaml"

module Fluxion::Config
  # Parses profile YAML into `YAML::Any` without the two lossy conversions the
  # stock core schema performs on a hand-written config file.
  #
  # A profile has no floating-point, octal or timestamp fields. Every plain
  # scalar that the core schema would turn into one of those is something the
  # author meant literally: `version: 1.20` is the release "1.20", not the
  # number 1.2; `mode: 0644` is the permission string, not the integer 420
  # (which then reads as mode 0420); `release: 2024-01-01` is a label, not a
  # `Time`. Those scalars are therefore kept as the text that was written.
  #
  # The same goes for the YAML 1.1 words. `[nmcli, radio, wifi, off]` names
  # the argument `off`, and the core schema hands back `false`, which the
  # string fields then print as "false" — a different command. So only the
  # literal `true` and `false` are booleans; `yes`, `no`, `on`, `off`, `y` and
  # `n` stay the words they are, and a flag field still reads them as a flag
  # (`Node#bool?`). An integer stays a number only when the number prints
  # back as what was written: `+3` and `1_000` are text.
  #
  # A mapping key is always the text that was written, for the same reason:
  # `env: {ON: "1"}` declares a variable called ON, not one called `true`.
  #
  # It also refuses a mapping that declares the same key twice. The stock
  # parser keeps the last one, so a profile with two `spec:` blocks silently
  # loses the first.
  module Document
    extend self

    # Line and column, counted from one, of everything written in a document,
    # by the path a diagnostic names it with (`Node.child_path`).
    alias Locations = Hash(String, {Int32, Int32})

    # A document and where each part of it sits in its file.
    record Located, document : YAML::Any, locations : Locations

    # Every document in `content`, in order. A profile file holds exactly one
    # today; the list is returned so a caller can say how many it found
    # instead of silently reading the first.
    def parse_all(content : String) : Array(YAML::Any)
      parse_located(content).map(&.document)
    end

    # The same, each with its locations, so that a diagnostic can name the
    # line as well as the path — a path like `spec.phases[3].steps[11]` means
    # counting list items in a long profile.
    def parse_located(content : String) : Array(Located)
      LiteralParser.new(content) do |parser|
        documents = parser.parse_all
        documents.map_with_index { |document, index| Located.new(document, parser.locations[index]) }
      end
    end

    # :nodoc:
    class LiteralParser < YAML::Schema::Core::Parser
      # One table per document, in the order the documents were read.
      getter locations = [] of Locations

      # The path of the node being parsed.
      @path = ""

      def new_document : YAML::Any
        @locations << Locations.new
        @path = ""
        super
      end

      # The stock implementation, noting where each element starts.
      protected def parse_sequence
        sequence = anchor new_sequence
        parent = @path
        index = 0

        parse_sequence(sequence) do
          @path = "#{parent}[#{index}]"
          @locations.last[@path] = @pull_parser.location
          add_to_sequence(sequence, parse_node)
          index += 1
        end

        @path = parent
        sequence
      end

      def new_scalar : YAML::Any
        text = @pull_parser.value
        plain = @pull_parser.scalar_style.plain? && @pull_parser.tag.nil?
        value = YAML::Schema::Core.parse_scalar(@pull_parser)
        YAML::Any.new(plain ? Document.literal(value, text) : value)
      end

      # The stock implementation with one addition: a key seen twice in the
      # same mapping is an error. Merge keys (`<<`) are exempt — overriding a
      # merged-in key is what they are for.
      protected def parse_mapping
        mapping = anchor new_mapping
        raw_mapping = mapping.as_h
        declared = Set(YAML::Any).new
        parent = @path

        parse_mapping(mapping) do
          tag = @pull_parser.tag
          line, column = @pull_parser.location
          key = parse_key
          key.as_s?.try do |name|
            @path = Node.child_path(parent, name)
            @locations.last[@path] = {line, column}
          end
          value = parse_node
          @path = parent

          if key.raw == "<<" && tag != "tag:yaml.org,2002:str" && merge(raw_mapping, value, declared)
            next
          end
          unless declared.add?(key)
            @pull_parser.raise("duplicate key '#{key.raw}' in the same mapping", line, column)
          end
          raw_mapping[key] = value
        end

        mapping
      end

      # A scalar key is its text, whatever the core schema would make of it:
      # nothing in a profile is keyed by a number, a boolean or a null, so
      # `1:`, `on:` and `~:` are names, and a reader that looks a name up
      # finds it. A quoted or tagged key was already a string.
      private def parse_key : YAML::Any
        return parse_node unless @pull_parser.kind.scalar?

        text = @pull_parser.value
        key = parse_node
        key.raw.is_a?(String) ? key : YAML::Any.new(text)
      end

      # Merged keys never override ones the mapping declares itself, whichever
      # comes first in the file — that is the YAML merge-key contract.
      private def merge(target : Hash(YAML::Any, YAML::Any), value : YAML::Any, declared : Set(YAML::Any)) : Bool
        sources = value.as_h?.try { |hash| [hash] } ||
                  value.as_a?.try { |list| list.compact_map(&.as_h?) if list.all?(&.as_h?) }
        return false unless sources

        sources.each do |source|
          source.each { |key, merged| target[key] = merged unless declared.includes?(key) || target.has_key?(key) }
        end
        true
      end
    end

    # Decides what a plain scalar becomes. See the module comment for why
    # anything but a null, a literal boolean and a plainly written integer
    # stays text.
    def literal(value, text : String) : YAML::Any::Type
      case value
      when Nil, String then value
        # `0644`, `0x1f`, `-012`, `+3`, `1_000`: the number is not what was
        # written, and the fields that want a number read the text anyway.
      when Int64 then value.to_s == text ? value : text
      when Bool  then text.downcase.in?("true", "false") ? value : text
      else            text
      end
    end
  end
end
