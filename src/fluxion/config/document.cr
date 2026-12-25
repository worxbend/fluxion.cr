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
  # Booleans, nulls and ordinary integers resolve as usual.
  #
  # It also refuses a mapping that declares the same key twice. The stock
  # parser keeps the last one, so a profile with two `spec:` blocks silently
  # loses the first.
  module Document
    extend self

    # Every document in `content`, in order. A profile file holds exactly one
    # today; the list is returned so a caller can say how many it found
    # instead of silently reading the first.
    def parse_all(content : String) : Array(YAML::Any)
      LiteralParser.new(content, &.parse_all)
    end

    # :nodoc:
    class LiteralParser < YAML::Schema::Core::Parser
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

        parse_mapping(mapping) do
          tag = @pull_parser.tag
          line, column = @pull_parser.location
          key = parse_node
          value = parse_node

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
    # floats, times, binary and zero-prefixed numbers stay text.
    def literal(value, text : String) : YAML::Any::Type
      case value
      when Float64, Time, Bytes then text
      when Int64                then zero_prefixed?(text) ? text : value
      when Nil, Bool, String    then value
      else                           text
      end
    end

    # `0644`, `0x1f`, `0o17`, `-012`: an integer in a base other than ten.
    # `0` alone is just zero.
    private def zero_prefixed?(text : String) : Bool
      digits = text.lchop('-').lchop('+')
      digits.size > 1 && digits.starts_with?('0')
    end
  end
end
