module Fluxion
  # A single `when` field's expected value(s).
  #
  # The manifest schema lets a matcher be written three ways — `distribution:
  # fedora`, `distribution: [fedora, arch]`, and `distribution: {oneOf: [...]}`
  # — which all mean "any of these". They are normalized here so evaluation has
  # one shape to reason about.
  struct Matcher
    getter values : Array(String)

    def initialize(values : Enumerable(String))
      @values = values.map(&.strip.downcase).reject(&.empty?).to_a
    end

    def self.of(value : String) : self
      new([value])
    end

    def empty? : Bool
      @values.empty?
    end

    # An unknown host fact never matches. Fluxion cannot detect a codename on
    # every distribution, and guessing "probably fine" would run Debian-only
    # work on a host it failed to identify.
    def matches?(actual : String?) : Bool
      return false unless actual
      normalized = actual.strip.downcase
      @values.any? { |value| value == normalized }
    end

    # For the facts a host can hold several of at once: it is both `cachyos`
    # and `arch`, and may have an Intel and an NVIDIA adapter.
    def matches_any?(actual : Enumerable(String)) : Bool
      actual.any? { |value| matches?(value) }
    end

    def to_s(io : IO) : Nil
      if @values.size == 1
        io << @values.first
      else
        io << "one of [" << @values.join(", ") << ']'
      end
    end
  end

  # A `when` guard on a phase, a step, or an item inside `commands`,
  # `shell-scripts`, or `file-writes`.
  #
  # Every declared field must match — fields are ANDed — while the values
  # inside one field are ORed. `oneOf` nests whole conditions and is ORed
  # against its siblings' AND.
  #
  # A condition is a pure function of the `HostFacts` and the PATH lookup it
  # is handed. It reads nothing ambient, so it can be evaluated at any point
  # in a run — at load, or just before the step it guards — and against a
  # host a spec made up.
  class Condition
    getter os_family : Matcher?
    getter distribution : Matcher?
    getter version : Matcher?
    getter codename : Matcher?
    getter architecture : Matcher?
    getter hostname : Matcher?
    getter gpu : Matcher?
    getter chassis : Matcher?
    getter virtualization : Matcher?

    # `env`: each named variable must be set, and equal one of the matcher's
    # values when it has one. A nil matcher asks only that it is set.
    getter environment : Hash(String, Matcher?)

    # `commands`: every one of these must be on PATH.
    getter required_commands : Array(String)

    # `commandExists`: at least one of these must be on PATH.
    getter any_commands : Array(String)

    # `oneOf`: at least one nested condition must match.
    getter branches : Array(Condition)

    def initialize(
      @os_family : Matcher? = nil,
      @distribution : Matcher? = nil,
      @version : Matcher? = nil,
      @codename : Matcher? = nil,
      @architecture : Matcher? = nil,
      @required_commands : Array(String) = [] of String,
      @any_commands : Array(String) = [] of String,
      @branches : Array(Condition) = [] of Condition,
      @hostname : Matcher? = nil,
      @gpu : Matcher? = nil,
      @chassis : Matcher? = nil,
      @virtualization : Matcher? = nil,
      @environment : Hash(String, Matcher?) = {} of String => Matcher?,
    )
    end

    # A condition that declares nothing always selects its entry.
    def empty? : Bool
      matchers.all?(Nil) && @environment.empty? &&
        @required_commands.empty? && @any_commands.empty? && @branches.empty?
    end

    # True when this condition restricts which distribution or family the entry
    # runs on, directly or inside a `oneOf` branch.
    #
    # Such an entry is the author saying "this one is for Arch" in a profile
    # that may target something else, so the declared target is the wrong thing
    # to validate its package manager against — see `Manifest`.
    def narrows_distribution? : Bool
      return true if @distribution || @os_family
      @branches.any?(&.narrows_distribution?)
    end

    # True when the answer can change while a run is in progress, because it
    # depends on what is on PATH and an earlier step may install it. A
    # condition built only from host facts is settled before the run starts.
    def depends_on_path? : Bool
      return true unless @required_commands.empty? && @any_commands.empty?
      @branches.any?(&.depends_on_path?)
    end

    # The first requirement the host itself does not meet, leaving aside
    # whether any command is on PATH.
    #
    # This is the part of a guard that is settled the moment the profile is
    # loaded: a machine does not change distribution half-way through a run.
    # What is on PATH does change — the phase before may be the one that
    # installs the tool — so the command checks are answered when the entry
    # is about to run, by `unmet_reason`.
    def unmet_host_reason(facts : HostFacts) : String?
      unmet_reason(facts, ->(_command : String) { true })
    end

    # Evaluates against detected host facts. The PATH lookup is injected so
    # `plan` can evaluate conditions without an executor and so specs can drive
    # it deterministically.
    def matches?(facts : HostFacts, &command_exists : String -> Bool) : Bool
      matches?(facts, command_exists)
    end

    def matches?(facts : HostFacts, command_exists : Proc(String, Bool)) : Bool
      unmet_reason(facts, command_exists).nil?
    end

    # Explains the first unmet requirement, for the skip reason printed in
    # `plan`, `dry-run`, and the TUI. Nil when the condition matches.
    #
    # Evaluation and explanation share one implementation so a condition can
    # never report "matched" while also producing a reason, or vice versa.
    def unmet_reason(facts : HostFacts, &command_exists : String -> Bool) : String?
      unmet_reason(facts, command_exists)
    end

    # Takes a `Proc` rather than a block because `oneOf` recurses, and Crystal
    # always inlines yielding calls.
    def unmet_reason(facts : HostFacts, command_exists : Proc(String, Bool)) : String?
      unmet_fact(facts) || unmet_environment(facts) || unmet_command(command_exists) ||
        unmet_branch(facts, command_exists)
    end

    private def unmet_fact(facts : HostFacts) : String?
      fact_checks(facts).each do |label, matcher, actual|
        next unless matcher
        next if matcher.matches_any?(actual)
        return "#{label} is #{describe(actual)}, needs #{matcher}"
      end
      nil
    end

    # `cachyos (arch)`: every name the host answers to, most specific first.
    private def describe(actual : Array(String)) : String
      return "unknown" if actual.empty?
      return actual.first if actual.size == 1
      "#{actual.first} (#{actual[1..].join(", ")})"
    end

    private def unmet_environment(facts : HostFacts) : String?
      @environment.each do |name, matcher|
        value = facts.environment[name]?
        return "environment variable #{name} is not set" if value.nil? || value.empty?
        next if matcher.nil? || matcher.matches?(value)
        return "environment variable #{name} is '#{value}', needs #{matcher}"
      end
      nil
    end

    private def unmet_command(command_exists : Proc(String, Bool)) : String?
      if missing = @required_commands.find { |command| !command_exists.call(command) }
        return "#{missing} is not on PATH"
      end

      unless @any_commands.empty? || @any_commands.any? { |command| command_exists.call(command) }
        return "none of [#{@any_commands.join(", ")}] is on PATH"
      end
      nil
    end

    private def unmet_branch(facts : HostFacts, command_exists : Proc(String, Bool)) : String?
      return if @branches.empty? || @branches.any?(&.matches?(facts, command_exists))
      "no oneOf branch matched"
    end

    # The declared fact matchers paired with the host values they check, in the
    # order the manifest schema documents them. A fact is a list because a
    # host can answer to more than one value; an empty list is "not detected"
    # and matches nothing.
    private def fact_checks(facts : HostFacts) : Array({String, Matcher?, Array(String)})
      [
        {"os family", @os_family, one(facts.family.try(&.config_name))},
        {"distribution", @distribution, facts.distribution_names},
        {"version", @version, one(facts.version)},
        {"codename", @codename, one(facts.codename)},
        {"architecture", @architecture, one(facts.architecture.try(&.config_name))},
        {"hostname", @hostname, one(facts.hostname)},
        {"gpu", @gpu, gpu_values(facts)},
        {"chassis", @chassis, one(facts.chassis)},
        {"virtualization", @virtualization, one(facts.virtualization)},
      ] of {String, Matcher?, Array(String)}
    end

    private def matchers : Array(Matcher?)
      [@os_family, @distribution, @version, @codename, @architecture,
       @hostname, @gpu, @chassis, @virtualization] of Matcher?
    end

    private def one(value : String?) : Array(String)
      value ? [value] : [] of String
    end

    # A machine whose PCI bus was read and holds no display adapter is `none`,
    # so `gpu: none` can select a headless box. An unreadable bus is unknown.
    private def gpu_values(facts : HostFacts) : Array(String)
      gpus = facts.gpus
      return [] of String unless gpus
      gpus.empty? ? ["none"] : gpus
    end
  end
end
