module Fluxion
  # What a finished process reported.
  struct ProcessResult
    getter exit_code : Int32
    getter stdout : String
    getter stderr : String
    getter elapsed : Time::Span

    def initialize(@exit_code : Int32, @stdout : String = "", @stderr : String = "", @elapsed : Time::Span = Time::Span.zero)
    end

    def success? : Bool
      @exit_code == 0
    end

    # stdout and stderr are merged by the process launcher, so `stderr` is
    # normally empty and this is effectively stdout. It stays a single accessor
    # so callers do not have to know that.
    def detail : String
      stderr = @stderr.strip
      return stderr unless stderr.empty?
      @stdout.strip
    end
  end

  # The outcome of one item.
  #
  # Modelled as a closed set of variants rather than a status code plus
  # optional fields, because "succeeded" and "paused for a logout" carry
  # genuinely different payloads and the renderers switch on all five.
  abstract struct StepResult
    abstract def item : String

    struct Success < StepResult
      getter item : String
      getter elapsed : Time::Span

      # Version the executor observed after installing, when it could tell.
      getter detected_version : String?

      def initialize(@item : String, @elapsed : Time::Span = Time::Span.zero, @detected_version : String? = nil)
      end
    end

    struct Failure < StepResult
      getter item : String
      getter error_message : String
      getter exit_code : Int32
      getter elapsed : Time::Span

      def initialize(@item : String, @error_message : String, @exit_code : Int32 = 1, @elapsed : Time::Span = Time::Span.zero)
      end
    end

    # The item did not run. Never a failure.
    #
    # Two different things end up here, and a summary that adds them together
    # cannot be read. Most skips mean the work is already there — the package
    # is installed, the command is on record — and the host is as the profile
    # asks: `in_place?`. The rest mean it was left out: a `when` that does not
    # hold here, a checkpoint a failure kept the run from reaching, a unit
    # that cannot be started where systemd is not running. Those items are not
    # in the declared state, and nothing went wrong either.
    #
    # Said by whoever decides the skip, because only it knows which this is;
    # a reader of `reason` would be guessing from the wording.
    struct Skipped < StepResult
      getter item : String
      getter reason : String
      getter? in_place : Bool

      def initialize(@item : String, @reason : String, @in_place : Bool = true)
      end

      # Left out on purpose, with the host not (or not known to be) as declared.
      def self.left_out(item : String, reason : String) : self
        new(item, reason, in_place: false)
      end
    end

    struct DryRun < StepResult
      getter item : String

      # Every word the item would run, in order. One command's argv when the
      # item is one command; `commands` keeps several apart.
      getter would_execute : Array(String)

      # The commands the item would run, one argv each. An item is often more
      # than one — create the directory, then write the file — and printed
      # from `would_execute` they read as a single command that takes
      # `write` as an argument to `mkdir`.
      getter commands : Array(Array(String))

      def initialize(@item : String, @would_execute : Array(String))
        @commands = @would_execute.empty? ? [] of Array(String) : [@would_execute]
      end

      def initialize(@item : String, @commands : Array(Array(String)))
        @would_execute = @commands.flatten
      end
    end

    # An explicit checkpoint: state is written, a resume command is printed,
    # and the run stops cleanly with the configured exit code.
    struct Paused < StepResult
      getter item : String
      getter message : String
      getter exit_code : Int32

      # Where to resume is `RunSummary#next_phase`, decided by the orchestrator
      # — the only thing that knows what comes next. The `nextPlanEntry` key in
      # `State::Store` is unrelated: it is the legacy Java spelling, kept
      # because those state files are read directly.
      def initialize(@item : String, @message : String, @exit_code : Int32 = 75)
      end
    end

    def failure? : Bool
      is_a?(Failure)
    end

    def success? : Bool
      is_a?(Success)
    end
  end

  # What a probe concluded about an item.
  #
  # `Unknown` is distinct from `NotInstalled` on purpose: the probe itself
  # failing is not evidence of absence, and the difference shows up in
  # `status --failed` and in whether `plan` says "would run" or
  # "would run (probe unknown)".
  abstract struct InstallationStatus
    abstract def item : String

    # How this status reads in `status`, in `plan`, and as a skipped item's
    # reason.
    #
    # Answered by each variant rather than by a `case` over the hierarchy,
    # which Crystal cannot check for exhaustiveness — a fifth variant whose arm
    # nobody added would write nothing at all, and render as an empty string
    # with no compile error to say so.
    abstract def to_s(io : IO) : Nil

    # A prior run recorded this as successfully installed.
    struct InstalledFromState < InstallationStatus
      getter item : String
      getter installed_at : Time
      getter version : String?

      def initialize(@item : String, @installed_at : Time, @version : String? = nil)
      end

      def to_s(io : IO) : Nil
        io << "installed (state"
        @version.try { |value| io << ": " << value }
        io << ')'
      end
    end

    # A live probe confirmed it is present right now.
    struct InstalledByProbe < InstallationStatus
      getter item : String
      getter detected_version : String?

      # Set when "installed" is the wrong word for a declared state that
      # holds: a package declared `state: absent` and absent is satisfied,
      # and a skip reason reading "installed" would say the opposite.
      getter description : String?

      def initialize(@item : String, @detected_version : String? = nil, @description : String? = nil)
      end

      def to_s(io : IO) : Nil
        if description = @description
          io << description
          return
        end
        io << "installed (probe"
        @detected_version.try { |value| io << ": " << value }
        io << ')'
      end
    end

    # Neither state nor probe can confirm it. Treated as absent.
    struct NotInstalled < InstallationStatus
      getter item : String

      # Set when the item is there but not as declared — a file whose content
      # or mode was changed, a unit enabled that should be disabled. "Not
      # installed" would send the reader looking for something missing.
      getter reason : String?

      def initialize(@item : String, @reason : String? = nil)
      end

      def to_s(io : IO) : Nil
        io << (@reason || "not installed")
      end
    end

    # The probe command itself failed. Treated conservatively as absent, but
    # reported differently so the user knows the answer is unreliable.
    struct Unknown < InstallationStatus
      getter item : String
      getter reason : String

      # Set when the probe works and only root could have answered it: a file
      # only root may read, asked about with no sudo credential to hand.
      #
      # Not the same as a probe whose tool is missing. That one may answer
      # differently the next time and until then the item runs; this one
      # would fail the same way on every run that has no other reason to
      # become root. So here the record of having applied the item, for the
      # same input, is allowed to answer instead — or a converged profile
      # holding one such file would need the password on every apply, just
      # to look.
      getter? needs_root : Bool

      def initialize(@item : String, @reason : String, @needs_root : Bool = false)
      end

      def to_s(io : IO) : Nil
        io << "unknown: " << @reason
      end
    end

    def installed? : Bool
      is_a?(InstalledFromState) || is_a?(InstalledByProbe)
    end
  end
end
