module Fluxion::Config
  # Substitutes `${...}` tokens across a WorkstationProfile document.
  #
  # Runs on the raw YAML tree before anything is mapped, so a variable can
  # appear in any string field. Only braced syntax is interpreted: `$(...)`,
  # backticks, globs, and bare `$VAR` stay literal, because those belong to
  # whatever shell eventually sees them. `$${name}` is the escape: it renders
  # a literal `${name}` and is never looked up.
  #
  # A name resolves, in this order, to:
  #
  # 1. a `spec.vars` entry — the profile's own declarations always win, so a
  #    var called `EDITOR` means the same thing in a terminal, over SSH and in
  #    a container;
  # 2. a built-in: `profile.*`, `host.*`, `HOME`, `USER`;
  # 3. `env.NAME`, the environment variable NAME, stated explicitly;
  # 4. a bare `NAME` from the environment, which is how `${NPM_TOKEN}` works.
  class Interpolator
    # The optional leading `$` is the escape marker.
    VARIABLE = /\$?\$\{([^}]*)\}/

    ENVIRONMENT_PREFIX = "env."

    # Fields whose contents are handed to a shell parser. Substituting into
    # them cannot be made safe without reimplementing every shell grammar, so
    # Fluxion never does — and `${...}` there is the shell's own syntax, which
    # is left for the shell. Pass data through `env`, or use structured
    # `command` plus `args`.
    private SHELL_EXPRESSION_SUFFIXES = %w[.unless .probeCommand]

    # The one list whose entries are steps. Matching on the path is what lets
    # a diagnostic name the step it came from, and what scopes the
    # shell-expression rules to the kinds that have them.
    private STEPS_PATH = /\Aspec\.phases\[\d+\]\.steps\z/

    getter diagnostics : DiagnosticCollector

    # `base_dir` is the directory holding the profile, exposed as
    # `${profile.dir}` so a profile can name the files shipped beside it.
    def initialize(@host : HostFacts, @diagnostics : DiagnosticCollector = DiagnosticCollector.new,
                   @base_dir : String? = nil)
      @spec_vars = {} of String => String
      @builtins = {} of String => String
    end

    def interpolate(root : Node) : YAML::Any
      @builtins = builtins(root)
      @spec_vars = resolve_spec_vars(root)
      raw = root.raw
      return YAML::Any.new(nil) unless raw
      walk(raw, "", nil)
    end

    # The value of `name`, or nil when nothing defines it. One function for
    # the document and for `spec.vars` referencing each other, so the two can
    # never disagree about precedence.
    private def lookup(name : String) : String?
      @spec_vars[name]? || @builtins[name]? || environment(name)
    end

    private def environment(name : String) : String?
      ENV[name.lchop(ENVIRONMENT_PREFIX)]?
    end

    # `Host` answers the user and home questions so that `${USER}`, `${HOME}`,
    # `${host.user}` and `${host.home}` agree with each other and with the
    # paths the rest of Fluxion resolves. A value that could not be determined
    # is left out rather than set to "": an empty `${USER}` in an argv is a
    # silent wrong command, an undefined one is a diagnostic.
    private def builtins(root : Node) : Hash(String, String)
      {
        "HOME"                 => Host.home,
        "USER"                 => Host.target_user,
        "host.user"            => Host.target_user,
        "host.home"            => Host.home,
        "host.hostname"        => @host.hostname,
        "host.os.name"         => @host.distribution_id || @host.family.try(&.config_name) || "linux",
        "host.os.id"           => @host.distribution_id,
        "host.os.distribution" => @host.distribution.try(&.config_name),
        "host.os.family"       => @host.family.try(&.config_name),
        "host.os.arch"         => @host.architecture.try(&.config_name),
        "profile.dir"          => @base_dir,
        "profile.name"         => root["metadata"]["name"].string?,
      }.compact.reject { |_, value| value.empty? }
    end

    # Resolves `spec.vars` against each other before the document is walked.
    # Only string values participate; `Schema` reports anything else.
    private def resolve_spec_vars(root : Node) : Hash(String, String)
      declared = root["spec"]["vars"]
      return {} of String => String unless declared.mapping?

      raw = declared.string_map

      resolved = {} of String => String
      raw.each_key { |key| resolve_var(key, raw, resolved, [] of String, declared.path) }
      resolved
    end

    private def resolve_var(key : String, raw : Hash(String, String), resolved : Hash(String, String), stack : Array(String), base_path : String) : String
      return resolved[key] if resolved.has_key?(key)

      if stack.includes?(key)
        @diagnostics.error("#{base_path}.#{key}", "contains a cyclic variable reference '${#{key}}'")
        return raw[key]? || ""
      end

      value = raw[key]? || ""
      stack.push(key)
      # An unresolved token is left as written: the walk visits `spec.vars`
      # like any other mapping and reports it there, with its path.
      substituted = replace(value) do |token, name|
        if raw.has_key?(name)
          resolve_var(name, raw, resolved, stack, base_path)
        else
          @builtins[name]? || environment(name) || token
        end
      end
      stack.pop

      resolved[key] = substituted
      substituted
    end

    private def walk(value : YAML::Any, path : String, step : StepContext?) : YAML::Any
      case raw = value.raw
      when Hash(YAML::Any, YAML::Any)
        # Keys are never interpolated: a variable naming a schema field would
        # make the document's shape depend on the environment.
        mapped = {} of YAML::Any => YAML::Any
        raw.each do |key, child|
          name = key.as_s? || key.to_s
          mapped[key] = walk(child, Node.child_path(path, name), step)
        end
        YAML::Any.new(mapped)
      when Array(YAML::Any)
        entries = raw.map_with_index do |child, index|
          child_step = path.matches?(STEPS_PATH) ? step_context(child) : step
          walk(child, "#{path}[#{index}]", child_step)
        end
        YAML::Any.new(entries)
      when String
        YAML::Any.new(substitute(raw, path, step))
      else
        value
      end
    end

    private def substitute(text : String, path : String, step : StepContext?) : String
      return text unless text.includes?("${")
      return shell_text(text, path, step) if shell_expression?(path, step)

      replace(text) do |token, name|
        value = lookup(name) unless name.empty?
        next value if value

        @diagnostics.error(describe(path, step), "references unresolved variable #{token}", unresolved_hint(name))
        token
      end
    end

    # A shell expression keeps its `${...}` for the shell. The one thing that
    # is refused is a name only Fluxion could resolve — a `spec.vars` entry or
    # a dotted built-in — because the shell would expand it to nothing and the
    # command would run with a hole in it.
    #
    # Nothing else is touched, the escape included: `$${x}` is bash for the
    # process id followed by `{x}`, and an inline script that writes a literal
    # `$${HOME}` for some other tool means exactly that. Unescaping it here
    # changed a script on its way to the interpreter.
    private def shell_text(text : String, path : String, step : StepContext?) : String
      replace(text, unescape: false) do |token, name|
        if profile_only?(name)
          @diagnostics.error(
            describe(path, step),
            "cannot interpolate #{token} inside a shell expression",
            "pass data through env, or use structured command plus args",
          )
        end
        token
      end
    end

    private def profile_only?(name : String) : Bool
      @spec_vars.has_key?(name) || name.starts_with?("host.") ||
        name.starts_with?("profile.") || name.starts_with?(ENVIRONMENT_PREFIX)
    end

    private def unresolved_hint(name : String) : String
      known = @spec_vars.keys + @builtins.keys
      close = known.find { |candidate| candidate.downcase == name.downcase } ||
              known.min_by? { |candidate| Levenshtein.distance(name, candidate) }
                .try { |candidate| candidate if Levenshtein.distance(name, candidate) <= 2 }
      hint = "define it under spec.vars or export it; write $${...} for a literal ${...}"
      close ? "did you mean ${#{close}}? Otherwise #{hint}" : hint
    end

    # Rewrites every `${name}` in `text`, yielding the whole token and the
    # trimmed name. An escaped `$${name}` is never yielded: it is rendered as
    # `${name}`, or left exactly as written when `unescape` is false. Written
    # against `MatchData` rather than `gsub` plus `$1` because Crystal scopes
    # `$~` to the enclosing method, so a block passed to `gsub` never sees the
    # match.
    private def replace(text : String, unescape : Bool = true, & : String, String -> String) : String
      String.build do |io|
        cursor = 0
        text.scan(VARIABLE) do |match|
          io << text[cursor...match.begin(0)]
          token = match[0]
          io << if token.starts_with?("$$")
            unescape ? token[1..] : token
          else
            yield token, (match[1]? || "").strip
          end
          cursor = match.end(0)
        end
        io << text[cursor..]
      end
    end

    private def shell_expression?(path : String, step : StepContext?) : Bool
      return false unless step
      return true if SHELL_EXPRESSION_SUFFIXES.any? { |suffix| path.ends_with?(suffix) }

      case step.kind
      when "assert"
        path.ends_with?(".spec.command")
      when "commands"
        path.matches?(/\.spec\.commands\[\d+\]\z/) || path.ends_with?(".run") || path.ends_with?(".shellCommand")
      when "shell-scripts"
        # An inline `content:` body is handed straight to an interpreter, so it
        # is a shell expression by definition. Substituting into it would be
        # the injection point this rule exists to close — and unlike `script:`,
        # whose file Fluxion never rewrites, the body is right here in the
        # profile where a `${}` looks harmless. `args` and `env` still
        # interpolate: those cross the boundary as separate argv entries.
        path.ends_with?(".content")
      else
        false
      end
    end

    private def describe(path : String, step : StepContext?) : String
      return path unless step
      "#{path} in step '#{step.name}'"
    end

    private def step_context(entry : YAML::Any) : StepContext?
      mapping = entry.as_h?
      return unless mapping
      name = mapping[YAML::Any.new("name")]?.try(&.as_s?)
      return unless name
      kind = mapping[YAML::Any.new("kind")]?.try(&.as_s?).try(&.strip.downcase)
      StepContext.new(name, kind || "")
    end

    # Which step a node belongs to, so errors can name it and so the
    # shell-expression rules can depend on the step's kind.
    private record StepContext, name : String, kind : String
  end
end
