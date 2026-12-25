module Fluxion::Config
  # Parses a manifest `when:` block.
  #
  # The block fails closed: anything in it that Fluxion cannot evaluate — a
  # key it does not know, a matcher with no value, a word outside a fact's
  # vocabulary — is a validation error rather than a guard that is quietly
  # dropped. A dropped guard selects the step on every host, which is the
  # opposite of what its author wrote.
  module ConditionParser
    extend self

    # Reserved for future typed semantics. Accepting them now would mean
    # guessing what they mean, and a guard that silently evaluates to true is
    # worse than one that does not exist.
    RESERVED = %w[files vars expression]

    # The facts with a closed vocabulary. A word outside it can never match,
    # so it is far more likely a typo than an intent.
    GPU_VENDORS    = %w[amd intel nvidia other none]
    CHASSIS        = %w[laptop desktop server other]
    VIRTUALIZATION = %w[none vm container]

    def parse(context : Context, node : Node) : Condition?
      return unless node.present?
      unless node.mapping?
        context.error(node.path, "when must be an object")
        return
      end

      unsupported = RESERVED.select { |field| node.has_key?(field) }
      unless unsupported.empty?
        context.error(node.path, "unsupported when conditions: #{unsupported.join(", ")}",
          "these are reserved until Fluxion has typed, fail-closed semantics for them")
        return
      end

      reported = context.diagnostics.errors.size
      context.expect_fields(node, Schema::WHEN)
      condition = build(context, node)

      # `when: {}` and `when: {oneOf: []}` guard nothing, so they would select
      # everything while looking like a restriction. Said only when nothing
      # more specific was: a block that is empty because its one matcher was
      # misspelt has already been told so.
      if condition.empty?
        if context.diagnostics.errors.size == reported
          context.error(node.path, "declares no condition",
            "one of #{Schema::WHEN.fields.keys.join(", ")}")
        end
        return
      end

      condition
    end

    private def build(context : Context, node : Node) : Condition
      Condition.new(
        os_family: matcher(context, node["os", "osFamily"], OsFamily.values.map(&.config_name),
          ->OsFamily.canonicalise(String)),
        distribution: matcher(context, node["distribution", "distributions"], nil, ->distribution_name(String)),
        # Free strings by design — a version or codename is whatever the host
        # reports, and there is no enum that owns their vocabulary.
        version: matcher(context, node["version"]),
        codename: matcher(context, node["codename"]),
        architecture: matcher(context, node["architecture", "architectures"],
          Architecture.values.map(&.config_name), ->Architecture.canonicalise(String)),
        hostname: matcher(context, node["hostname"], nil, ->short_hostname(String)),
        gpu: matcher(context, node["gpu"], GPU_VENDORS),
        chassis: matcher(context, node["chassis"], CHASSIS),
        virtualization: matcher(context, node["virtualization"], VIRTUALIZATION),
        environment: environment(context, node["env"]),
        required_commands: node["commands"].string_list,
        any_commands: node["commandExists"].string_list,
        branches: branches(context, node["oneOf"]),
      )
    end

    # Built into a pre-typed array rather than mapped: `parse` recurses here,
    # and Crystal cannot infer the element type mid-resolution.
    private def branches(context : Context, node : Node) : Array(Condition)
      branches = [] of Condition
      node.items.each do |branch|
        parsed = parse(context, branch)
        branches << parsed if parsed
      end
      branches
    end

    # A distribution is matched against the host's own os-release ID and the
    # base distribution it maps to (`HostFacts#distribution_names`), so the
    # word is compared as written: `cachyos` must not be folded into `arch`,
    # or it would select plain Arch too. Only the spellings that name the base
    # itself are folded.
    private def distribution_name(value : String) : String
      case value.strip.downcase
      when "archlinux", "arch-linux" then "arch"
      else                                value
      end
    end

    # The host fact is the short name (`Host.hostname`), so that is what a
    # matcher is held to: `tower.lan`, copied from `hostname` on a machine
    # that reports its FQDN, could otherwise never match anything.
    private def short_hostname(name : String) : String
      name.split('.').first
    end

    # Accepts the three shapes the schema allows for one matcher: a scalar, a
    # list, or an object with `oneOf` / `equals` / `value`.
    #
    # `canonicalise` maps each written value onto the spelling the host fact
    # will be compared against, so `architecture: x86_64` matches an amd64
    # host the way the same word does in every other field. `vocabulary`, when
    # the fact has one, is checked after that.
    private def matcher(context : Context, node : Node, vocabulary : Array(String)? = nil,
                        canonicalise : Proc(String, String)? = nil) : Matcher?
      return unless node.present?

      values = matcher_values(node)
      values = values.map { |value| canonicalise.call(value).as(String) } if canonicalise
      matcher = Matcher.new(values)

      if matcher.empty?
        context.error(node.path, "names no value to match",
          "a string, a list of strings, or an object with oneOf")
        return
      end

      reject_unknown_values(context, node, matcher, vocabulary) if vocabulary
      matcher
    end

    private def matcher_values(node : Node) : Array(String)
      return node.string_list unless node.mapping?

      %w[oneOf equals value].each do |key|
        child = node[key]
        return child.string_list if child.present?
      end
      [] of String
    end

    private def reject_unknown_values(context : Context, node : Node, matcher : Matcher,
                                      vocabulary : Array(String)) : Nil
      unknown = matcher.values - vocabulary
      return if unknown.empty?

      hint = "one of #{vocabulary.join(", ")}"
      # The commonest wrong guess: `os` is the distribution family here.
      hint += "; every host Fluxion runs on is Linux, so drop the guard" if unknown.includes?("linux")
      context.error(node.path, "can never match: #{unknown.join(", ")}", hint)
    end

    # `env: NAME` and `env: [A, B]` ask that the variables are set;
    # `env: {NAME: value}` asks for a value, in any shape a matcher takes.
    private def environment(context : Context, node : Node) : Hash(String, Matcher?)
      required = {} of String => Matcher?
      return required unless node.present?

      if node.mapping?
        # Dropped without a word, such an entry would leave the guard weaker
        # than it was written.
        node.non_string_keys.each do |key|
          context.error(node.path, "has a key that is not a string: #{key}", "a key is a variable name")
        end
        node.each_entry do |name, value|
          next unless environment_name?(context, value.path, name)
          required[name] = matcher(context, value)
        end
      else
        check_environment_list(context, node)
        node.string_list.each do |name|
          required[name] = nil if environment_name?(context, node.path, name)
        end
      end
      required
    end

    private def check_environment_list(context : Context, node : Node) : Nil
      return unless node.sequence?
      node.each_item do |item|
        context.error(item.path, "must be a variable name", "use env: {NAME: value} to match a value") unless item.scalar?
      end
    end

    private def environment_name?(context : Context, path : String, name : String) : Bool
      return true if ShellEnvironmentVariable.portable_name?(name)
      context.error(path, "'#{name}' is not an environment variable name",
        "letters, digits and underscore, not starting with a digit")
      false
    end
  end
end
