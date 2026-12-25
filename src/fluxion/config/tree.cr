require "yaml"

module Fluxion::Config
  # Small helpers for rewriting a raw YAML tree.
  #
  # Shorthand expansion and overlay merging both run before a profile is
  # interpolated and parsed, so they work on `YAML::Any` rather than on
  # `Node`. Nothing here mutates its argument: a document with anchors shares
  # one `YAML::Any` between every alias, and editing it in place would change
  # places the author never wrote.
  module Tree
    extend self

    alias Mapping = Hash(YAML::Any, YAML::Any)

    def key(name : String) : YAML::Any
      YAML::Any.new(name)
    end

    def child(value : YAML::Any?, name : String) : YAML::Any?
      value.try(&.as_h?).try(&.[key(name)]?)
    end

    def text(value : YAML::Any?) : String?
      value.try(&.as_s?).try(&.strip).presence
    end

    def null?(value : YAML::Any?) : Bool
      value.nil? || value.raw.nil?
    end

    # A copy of `mapping` with `name` set, keeping the position of a key that
    # was already there so a rewritten document reads in the order written.
    def with(mapping : Mapping, name : String, value : YAML::Any) : Mapping
      copy = mapping.dup
      copy[key(name)] = value
      copy
    end

    def without(mapping : Mapping, *names : String) : Mapping
      mapping.reject { |entry, _| names.includes?(entry.as_s?) }
    end

    def mapping(pairs : Hash(String, YAML::Any)) : YAML::Any
      YAML::Any.new(pairs.transform_keys { |name| key(name) })
    end

    def list(items : Array(YAML::Any)) : YAML::Any
      YAML::Any.new(items)
    end
  end
end
