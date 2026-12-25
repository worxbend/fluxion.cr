module Fluxion::Config
  # Holds one mapping of a profile to its declared `Fields`.
  #
  # Two classes of mistake are caught here and nowhere else, because the
  # parsers only ever read the keys they know: a key nothing reads (a typo'd
  # `dependsOn` silently drops the ordering, a typo'd `when` runs the step
  # unguarded), and a value of the wrong YAML shape, which the lenient field
  # accessors would otherwise turn into the field's default.
  struct FieldCheck
    def initialize(@context : Context)
    end

    # Checks `node` and everything nested below it that `fields` describes.
    # Anything that is not a mapping is left to the caller, which knows
    # whether a scalar shorthand is allowed in that position.
    def check(node : Node, fields : Fields) : Nil
      return unless node.mapping?

      ReadAudit.current.try(&.checked.[]=(node.path, fields))
      named_keys(node)
      node.each_entry do |key, value|
        if field = fields[key]
          check_value(value, field)
        else
          unknown(value, key, fields)
        end
      end
    end

    # No reader ever sees an entry whose key is not a string, so a mapping
    # holding one would lose it without a word — in a free-key mapping (`env`,
    # `vars`) as much as in one with declared fields.
    private def named_keys(node : Node) : Nil
      node.non_string_keys.each do |key|
        @context.error(node.path, "has a key that is not a string: #{key}", "a key is a single name")
      end
    end

    private def unknown(value : Node, key : String, fields : Fields) : Nil
      hint = if suggestion = fields.suggestion_for(key)
               "did you mean '#{suggestion}'?"
             else
               "accepted here: #{fields.keys.sort!.join(", ")}"
             end
      @context.error(value.path, "unknown field '#{key}'", hint)
    end

    # A key written with no value (`sudo:`) reads as absent everywhere else,
    # so it is not a shape error here either.
    private def check_value(value : Node, field : Field) : Nil
      return if value.null?

      case field.shape
      in .text?      then expect(value, value.scalar?, "must be a string")
      in .flag?      then expect(value, !value.bool?.nil?, "must be true or false")
      in .number?    then expect(value, !value.int?.nil?, "must be a whole number")
      in .text_list? then check_text_list(value)
      in .text_map?  then check_text_map(value)
      in .object?    then check_object(value, field.fields)
      in .items?     then check_items(value, field.fields)
      in .entries?   then check_entries(value, field.fields)
      in .free?      then check_nested(value, field.fields)
      end
    end

    private def expect(value : Node, ok : Bool, message : String) : Bool
      @context.error(value.path, message, "got #{describe(value)}") unless ok
      ok
    end

    private def describe(value : Node) : String
      return "an object" if value.mapping?
      return "a list" if value.sequence?
      return "nothing" if value.null?
      "'#{value.string?}'"
    end

    private def check_text_list(value : Node) : Nil
      return if value.scalar?
      return unless expect(value, value.sequence?, "must be a string or a list of strings")
      value.each_item { |item| expect(item, item.scalar?, "must be a string") }
    end

    private def check_text_map(value : Node) : Nil
      return unless expect(value, value.mapping?, "must be an object of string values")
      named_keys(value)
      value.each_entry { |_, entry| expect(entry, entry.scalar?, "must be a string") }
    end

    private def check_object(value : Node, fields : Fields?) : Nil
      return unless expect(value, value.mapping?, "must be an object")
      check_nested(value, fields)
    end

    private def check_items(value : Node, fields : Fields?) : Nil
      return unless expect(value, value.sequence?, "must be a list")
      value.each_item { |item| check_nested(item, fields) }
    end

    private def check_entries(value : Node, fields : Fields?) : Nil
      return unless expect(value, value.mapping?, "must be an object")
      named_keys(value)
      value.each_entry { |_, entry| check_nested(entry, fields) }
    end

    private def check_nested(value : Node, fields : Fields?) : Nil
      check(value, fields) if fields
    end
  end
end
