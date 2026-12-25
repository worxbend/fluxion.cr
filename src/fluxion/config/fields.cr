module Fluxion::Config
  # The shape of one field's value. Deliberately coarse: it says what YAML
  # node a field takes, which is all `Context#expect_fields` enforces and all a
  # generated JSON Schema needs. Finer rules (a URL must be https, a mode must
  # be octal) stay with the parser that owns the field.
  enum Shape
    # A single scalar, read as a string.
    Text
    # `true` or `false`.
    Flag
    # A whole number.
    Number
    # A scalar or a list of scalars — `dependsOn: base` and `dependsOn: [base]`.
    TextList
    # A mapping of free keys to scalars — `vars`, `locale`, git `entries`.
    TextMap
    # A mapping with a declared set of keys.
    Object
    # A list. Items that are mappings take the declared keys; a parser may
    # also accept scalar shorthand items (`packages: [git]`).
    Items
    # A mapping of free keys; values that are mappings take the declared keys
    # (`env: {TOKEN: {value: x, sensitive: true}}`).
    Entries
    # Several shapes are accepted and the parser tells them apart. A mapping
    # still takes the declared keys when there are any.
    Free
  end

  # One accepted key: the shape of its value and, for the shapes that nest,
  # the fields of the nested mapping.
  record Field, shape : Shape, fields : Fields? = nil

  # The accepted keys of one mapping in a profile.
  #
  # This is the single statement of what a profile may contain. Validation
  # rejects any key that is not listed here, so a parser that starts reading a
  # new key must list it here too — otherwise every profile using it fails
  # with "unknown field". `aliases` maps an accepted alternative spelling onto
  # the canonical key so tooling built on these tables (a JSON Schema, field
  # help) can show one name per field.
  class Fields
    getter label : String
    getter fields : Hash(String, Field)
    getter aliases : Hash(String, String)

    def initialize(@label : String, @fields : Hash(String, Field),
                   @aliases : Hash(String, String) = {} of String => String)
    end

    def [](key : String) : Field?
      @fields[key]? || @aliases[key]?.try { |canonical| @fields[canonical]? }
    end

    # Every spelling a profile may use, canonical names first.
    def keys : Array(String)
      @fields.keys + @aliases.keys
    end

    # These fields plus `extra`, for the mappings that share a common block.
    def with(label : String, extra : Hash(String, Field),
             aliases : Hash(String, String) = {} of String => String) : Fields
      Fields.new(label, @fields.merge(extra), @aliases.merge(aliases))
    end

    # The closest accepted key to a misspelt one, when one is close enough to
    # be a plausible typo. Case-only differences always qualify: `dependson`
    # for `dependsOn` is the commonest mistake there is.
    def suggestion_for(key : String) : String?
      lowered = key.downcase
      exact = keys.find { |candidate| candidate.downcase == lowered }
      return exact if exact

      # An abbreviation is not within any edit distance worth allowing:
      # `distro` for `distribution`. It shares nearly all of itself with the
      # start of the field it stands for.
      abbreviated = keys.max_by? { |candidate| shared_prefix(lowered, candidate.downcase) }
      if abbreviated && (shared = shared_prefix(lowered, abbreviated.downcase)) >= 4 && shared >= lowered.size - 1
        return abbreviated
      end

      # One slip in a short key, two or more in a long one. Anything looser
      # starts suggesting `os` for `on`.
      budget = key.size <= 3 ? 1 : Math.max(2, key.size // 3)
      keys.map { |candidate| {Levenshtein.distance(key.downcase, candidate.downcase), candidate} }
        .select { |distance, _| distance <= budget }
        .min_by? { |distance, _| distance }
        .try(&.last)
    end

    private def shared_prefix(left : String, right : String) : Int32
      left.each_char.zip(right.each_char).take_while { |a, b| a == b }.size
    end
  end
end
