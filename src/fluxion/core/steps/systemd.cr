module Fluxion
  # Which systemd manager a unit belongs to.
  enum SystemdScope
    System
    User

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "system" then System
      when "user"   then User
      end
    end

    def flag : String
      "--#{config_name}"
    end

    def privileged? : Bool
      system?
    end

    def config_name : String
      to_s.downcase
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # Desired runtime state for a unit.
  enum SystemdState
    Started
    Stopped
    Unchanged

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "started"   then Started
      when "stopped"   then Stopped
      when "unchanged" then Unchanged
      end
    end

    def config_name : String
      to_s.downcase
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # One unit inside a `systemd-unit` step.
  struct SystemdUnit
    # Unit states that have no `[Install]` section and are therefore reachable
    # only as a dependency. Passing one to `enable` is an error, so Fluxion
    # treats an already-correct unit as satisfied instead.
    NOT_ENABLEABLE = %w[static indirect generated transient alias]

    ALREADY_ENABLED = %w[enabled enabled-runtime]

    getter unit : String

    # What should happen at boot. False is a state to reach — the unit is
    # disabled — not "leave it alone".
    getter? enabled : Bool
    getter state : SystemdState

    # Three answers: true masks the unit, false lifts a mask that is there,
    # and nil — the profile does not say — leaves masking to whoever did it.
    getter masked : Bool?

    def initialize(@unit : String, @enabled : Bool = true, @state : SystemdState = SystemdState::Unchanged, @masked : Bool? = nil)
    end

    # Masking is a refusal to start, so it cannot coexist with enabling.
    def masked? : Bool
      @masked == true
    end

    def unmask? : Bool
      @masked == false
    end

    # A bare name is a `.service`.
    def qualified_name : String
      @unit.includes?('.') ? @unit : "#{@unit}.service"
    end
  end

  # `type: systemd-unit` — enable or disable, start or stop, mask or unmask units.
  class SystemdUnitStep < Step
    getter scope : SystemdScope
    getter units : Array(SystemdUnit)

    def initialize(
      name : String,
      @units : Array(SystemdUnit),
      @scope : SystemdScope = SystemdScope::System,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "systemd-unit"
    end

    def item_type : ItemType
      ItemType::SystemdUnit
    end

    def required_commands : Array(String)
      ["systemctl"]
    end

    def items : Array(ItemRef)
      @units.map { |unit| item(unit.qualified_name, "systemd-unit") }
    end

    # An item key is the unit's name, and every field that says what should
    # happen to that unit — enabled, masked, started or stopped — lives beside
    # it and reached no digest. Turning `enabled: true` into `masked: true` is
    # the opposite instruction under an unchanged key, so a completed phase was
    # skipped and the unit kept running.
    def content_digest : String?
      return if @units.empty?
      inputs = ["scope=#{@scope}"]
      @units.each do |unit|
        inputs << "unit=#{unit.qualified_name}"
        inputs << "enabled=#{unit.enabled?}"
        inputs << "state=#{unit.state}"
        inputs << "masked=#{unit.masked?}"
        # Only when set, so a profile that never mentions it keeps the
        # fingerprint it had before the field had a third answer.
        inputs << "unmask=true" if unit.unmask?
      end
      Step.digest_of(inputs)
    end

    # One unit's declared state.
    def item_digest(key : String) : String?
      unit = @units.find { |candidate| candidate.qualified_name == key }
      return unless unit

      inputs = ["scope=#{@scope}", "enabled=#{unit.enabled?}", "state=#{unit.state}", "masked=#{unit.masked?}"]
      inputs << "unmask=true" if unit.unmask?
      Step.digest_of(inputs)
    end

    def summary : String
      "#{Text.pluralize(@units.size, "unit")} (#{@scope})"
    end
  end
end
