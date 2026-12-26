module Fluxion
  # `type: assert` — require a host condition before continuing.
  #
  # Distinct from a `shell-command` with `continueOnError: false` because the
  # failure message is written for a human who has to go fix something, not
  # for a debugging session.
  class AssertStep < Step
    DEFAULT_SHELL = "/bin/bash"

    getter command : String
    getter message : String
    getter shell : String
    getter working_dir : String?

    def initialize(
      name : String,
      @command : String,
      @message : String,
      @shell : String = DEFAULT_SHELL,
      @working_dir : String? = nil,
      description : String? = nil,
    )
      super(name, description, false, nil)
    end

    def kind : String
      "assert"
    end

    def item_type : ItemType
      ItemType::Assert
    end

    def items : Array(ItemRef)
      [item(@name, "assert")]
    end

    def summary : String
      "assert #{@name}"
    end

    def mutating? : Bool
      false
    end

    def rechecked_every_run? : Bool
      true
    end

    def argv : Array(String)
      [@shell, "-lc", @command]
    end
  end

  # `type: manual` — model a human checkpoint.
  #
  # The probe is what makes this more than a printed reminder: when it passes,
  # the checkpoint is recorded in state and never asked for again.
  class ManualStep < Step
    getter message : String

    def initialize(
      name : String,
      @message : String,
      description : String? = nil,
      probe_command : String? = nil,
    )
      super(name, description, false, probe_command)
    end

    def kind : String
      "manual"
    end

    def item_type : ItemType
      ItemType::Manual
    end

    def items : Array(ItemRef)
      [item(@name, "manual")]
    end

    def summary : String
      "manual: #{@message}"
    end

    def mutating? : Bool
      false
    end
  end

  # `kind: interrupt` — write a resumable checkpoint and stop cleanly.
  class InterruptStep < Step
    DEFAULT_EXIT_CODE = 75

    enum ResumeMode
      # Record this entry as complete and resume at the next one.
      Next
      # Resume at this entry, so it runs again.
      Current

      def self.from_config?(value : String?) : self?
        return unless value
        case value.strip.downcase
        when "next"    then Next
        when "current" then Current
        end
      end

      def config_name : String
        to_s.downcase
      end

      def to_s(io : IO) : Nil
        io << config_name
      end
    end

    getter message : String
    getter instructions : Array(String)
    getter resume_from : ResumeMode
    getter exit_code : Int32

    def initialize(
      name : String,
      @message : String,
      @instructions : Array(String) = [] of String,
      @resume_from : ResumeMode = ResumeMode::Next,
      @exit_code : Int32 = DEFAULT_EXIT_CODE,
      description : String? = nil,
    )
      super(name, description, false, nil)
    end

    def kind : String
      "interrupt"
    end

    def item_type : ItemType
      ItemType::Interrupt
    end

    def items : Array(ItemRef)
      [item(@name, "interrupt")]
    end

    def summary : String
      "interrupt: #{@message}"
    end

    def mutating? : Bool
      false
    end

    def halts? : Bool
      true
    end
  end
end
