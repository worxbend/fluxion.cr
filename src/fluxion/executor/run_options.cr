module Fluxion::Executor
  # What a run asks before it runs an item.
  enum RunMode
    # Ask the host. An item its probe finds already satisfied is skipped; one
    # that nothing can probe runs once and is then skipped for as long as
    # state records it, for the same content. This is what `fluxion apply`
    # does: the profile says how the machine should be, and a second apply of
    # a machine that already is that way does nothing.
    Converge
    # Ask nothing and run everything, whatever the host or state say.
    Force
    # Ask the host only. State is ignored, so an item with no probe runs again.
    LiveReprobe

    def self.from_options(force : Bool, reprobe : Bool) : self
      return Force if force
      reprobe ? LiveReprobe : Converge
    end

    def probes? : Bool
      !force?
    end

    # Whether state may answer for an item. Only ever for one that has no
    # probe: where the host can be asked, the host is the truth, and a record
    # of having installed something says nothing about it still being there.
    def trusts_state? : Bool
      converge?
    end
  end

  # Options for one run.
  struct RunOptions
    getter mode : RunMode

    # Emit what would happen without doing any of it.
    getter? dry_run : Bool

    # Probe and report, installing nothing.
    getter? probe_only : Bool

    # Approves items that declared `confirm`. Fluxion never prompts for these
    # interactively — a run that pauses for input is a run that hangs in CI.
    getter? approved : Bool

    # Restrict the run to these phases.
    getter only_phases : Array(String)

    # Skip every phase before this one.
    getter from_phase : String?

    # The name state is kept under: the profile's `metadata.name` unless
    # `--profile` chose another.
    getter profile_name : String

    def initialize(
      @mode : RunMode = RunMode::Converge,
      @dry_run : Bool = false,
      @probe_only : Bool = false,
      @approved : Bool = false,
      @only_phases : Array(String) = [] of String,
      @from_phase : String? = nil,
      @profile_name : String = "default",
    )
    end

    # True when nothing may touch the host.
    def read_only? : Bool
      @dry_run || @probe_only
    end

    # True when the run covers only part of the profile, so that finishing
    # it says nothing about the rest.
    def partial? : Bool
      !@only_phases.empty? || !@from_phase.nil?
    end

    # These options for a run of exactly `phases`, and still a partial one.
    #
    # For a caller that has already cut the profile down to what is to run —
    # the terminal UI's selector. `--from-phase` is dropped because the phase
    # it names may be one the user then took out.
    def restricted_to(phases : Array(String)) : RunOptions
      RunOptions.new(mode: @mode, dry_run: @dry_run, probe_only: @probe_only, approved: @approved,
        only_phases: phases, from_phase: nil, profile_name: @profile_name)
    end
  end

  # What a finished run amounted to.
  #
  # A class rather than a struct: it is threaded through phase and step execution
  # and mutated there, and a struct would be copied at each call so every
  # increment would be lost.
  class RunSummary
    property succeeded = 0
    property failed = 0
    property skipped = 0
    property dry_run = 0
    property paused = 0

    # Phases that failed, and phases blocked by a failed dependency. A phase
    # whose only failures were tolerated ones — items of a step that declared
    # `continueOnError: true` — is in neither list: those failures are counted
    # in `failed` and fail the run, but they block nothing.
    property failed_phases = [] of String
    property blocked_phases = [] of String

    # Things the user has to hear about that are not an item's outcome: state
    # that could not be read or written.
    getter warnings = [] of String

    # Where to resume from, when the run stopped early.
    property next_phase : String?

    # The exit code the checkpoint that stopped the run asked for.
    #
    # A profile may set `interrupt.exitCode`, and the parser range-checks it,
    # but the value used to stop here: `RunSummary` counted pauses and nothing
    # else, so the CLI always returned 75 and a wrapper script branching on a
    # custom code never fired. The first checkpoint wins, because it is the one
    # that ended the run.
    property paused_exit_code : Int32?

    # A `prompt-logout` phase completed and stopped the run. It is a
    # checkpoint like an interrupt step, so the CLI reports it with the same
    # exit code (75): a wrapper that runs several profiles in turn has to know
    # to stop there rather than carry on as if the run had simply finished.
    property? logout_required = false

    def initialize
    end

    def record(result : StepResult) : Nil
      case result
      when StepResult::Success then @succeeded += 1
      when StepResult::Failure then @failed += 1
      when StepResult::Skipped then @skipped += 1
      when StepResult::DryRun  then @dry_run += 1
      when StepResult::Paused
        @paused += 1
        @paused_exit_code ||= result.exit_code
      end
    end

    def ok? : Bool
      @failed.zero? && @failed_phases.empty?
    end

    # True when the run stopped before the end of the profile and running it
    # again is how to carry on: a checkpoint, a logout, a cancellation.
    def resumable? : Bool
      @paused > 0 || logout_required? || !@next_phase.nil?
    end

    def warn(message : String) : Nil
      @warnings << message unless @warnings.includes?(message)
    end

    def to_s(io : IO) : Nil
      io << "ok=" << @succeeded << " failed=" << @failed << " skipped=" << @skipped
      io << " dry_run=" << @dry_run << " paused=" << @paused
    end
  end
end
