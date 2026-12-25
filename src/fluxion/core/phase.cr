module Fluxion
  # A group of steps that run together, ordered against other phases by
  # `dependsOn`.
  class Phase
    getter name : String
    getter description : String
    getter depends_on : Array(String)
    getter steps : Array(Step)
    getter restart_policy : RestartPolicy

    # When false, the first failed item ends the phase there, fails it, and
    # blocks every phase that depends on it. With the default true the phase
    # runs to its end; whether it then counts as failed depends on what
    # failed — see `Executor::Orchestrator`.
    getter? continue_on_step_error : Bool

    # The phase's `when` guard. Nil when the phase declared none.
    #
    # Carried to the run rather than settled when the profile is loaded,
    # because part of it can change while the run is under way: a guard on a
    # command an earlier phase installs is unmet at load and met by the time
    # this phase is reached.
    getter condition : Condition?

    def initialize(
      @name : String,
      @steps : Array(Step),
      @depends_on : Array(String) = [] of String,
      @restart_policy : RestartPolicy = RestartPolicy::None.new,
      @continue_on_step_error : Bool = true,
      @description : String = "",
      @condition : Condition? = nil,
    )
    end

    def items : Array(ItemRef)
      @steps.flat_map(&.items)
    end

    # This phase with some of its steps, or some of its dependencies, and
    # everything else as declared.
    def narrowed(steps : Array(Step) = @steps, depends_on : Array(String) = @depends_on) : Phase
      Phase.new(@name, steps,
        depends_on: depends_on,
        restart_policy: @restart_policy,
        continue_on_step_error: @continue_on_step_error,
        description: @description,
        condition: @condition)
    end

    # True when finishing this phase ends the run and writes a resume point.
    def halts? : Bool
      @restart_policy.halts? || @steps.any?(&.halts?)
    end

    # True when a step here checks the host afresh on every apply, which means
    # the phase is never done on the strength of an earlier run alone. Its
    # other steps are still skipped item by item from state or a probe.
    def rechecked_every_run? : Bool
      @steps.any?(&.rechecked_every_run?)
    end

    def to_s(io : IO) : Nil
      io << @name
    end
  end

  # Profile-level execution defaults. Each is optional so "not stated" stays
  # distinguishable from "explicitly false" — a per-entry setting overrides the
  # default, but only when a default exists.
  struct Policy
    getter dry_run : Bool?
    getter continue_on_error : Bool?
    getter require_sudo : Bool?

    def initialize(@dry_run : Bool? = nil, @continue_on_error : Bool? = nil, @require_sudo : Bool? = nil)
    end

    def self.empty : self
      new
    end
  end

  # A step or source that host facts or a `when` rule excluded.
  #
  # Recorded rather than dropped so `plan`, `dry-run`, `apply`, and the TUI can
  # all show what was skipped and why — silence would look like the entry was
  # never in the profile.
  struct SkippedPlanEntry
    getter name : String
    getter kind : String
    getter reason : String

    def initialize(@name : String, @kind : String, @reason : String)
    end
  end

  # A repository or remote declared under `spec.sources`, paired with the
  # package manager it belongs to.
  #
  # A source setup runs just before the first step that installs with its
  # manager (executor/source_setups.cr), and is reported as skipped work when
  # no selected entry uses that manager.
  struct SourceSetup
    getter step : Step
    getter package_manager : PackageManager

    def initialize(@step : Step, @package_manager : PackageManager)
    end

    def name : String
      @step.name
    end

    def items : Array(ItemRef)
      @step.items
    end
  end

  # A fully validated profile, ready to plan or execute.
  class Profile
    getter name : String
    getter target : TargetOs
    getter policy : Policy
    getter phases : Array(Phase)
    getter skipped_plan_entries : Array(SkippedPlanEntry)
    getter source_setups : Array(SourceSetup)

    # Directory the profile was loaded from. Relative script, working-directory,
    # and `creates` paths resolve against this, so a profile stays portable
    # regardless of where it is run from.
    getter base_dir : String

    def initialize(
      @name : String,
      @target : TargetOs,
      @phases : Array(Phase),
      @policy : Policy = Policy.empty,
      @skipped_plan_entries : Array(SkippedPlanEntry) = [] of SkippedPlanEntry,
      @source_setups : Array(SourceSetup) = [] of SourceSetup,
      @base_dir : String = Dir.current,
    )
    end

    def steps : Array(Step)
      @phases.flat_map(&.steps)
    end

    def items : Array(ItemRef)
      @phases.flat_map(&.items)
    end

    # The steps that would run here with a package manager this host's
    # distribution does not have. A step whose own `when` excludes the host
    # is not one of them, whether it was dropped at load or is still carried
    # with its condition for evaluation at run time.
    def steps_foreign_to(host : HostFacts) : Array(Step)
      steps.select do |step|
        next false unless step.foreign_to?(host)
        condition = step.condition
        condition.nil? || condition.matches?(host) { |command| Host.command_exists?(command) }
      end
    end

    def phase?(name : String) : Phase?
      @phases.find { |phase| phase.name == name }
    end

    # This profile with only `phases` in it — phases of this profile, or
    # narrower copies of them. A dependency on a phase that is no longer
    # there is dropped, as the orchestrator treats one outside the run: it
    # does not hold a kept phase back.
    def restricted_to(phases : Array(Phase)) : Profile
      kept = phases.map(&.name).to_set
      Profile.new(
        @name,
        @target,
        phases.map { |phase| phase.narrowed(depends_on: phase.depends_on.select { |name| kept.includes?(name) }) },
        policy: @policy,
        skipped_plan_entries: @skipped_plan_entries,
        source_setups: @source_setups,
        base_dir: @base_dir,
      )
    end

    # Phases in run order: declaration order, except that a phase waits for
    # the phases it depends on.
    #
    # Each turn takes the first declared phase whose dependencies have all
    # been placed. It used to take every such phase per round, which sorted
    # by depth instead: declared `base`, `desktop` (dependsOn base),
    # `finalize`, the profile ran base, finalize, desktop — a closing phase
    # with no `dependsOn` of its own jumped ahead of the work it was written
    # to follow, its `when: commandExists` guards were asked before the tool
    # was installed, and `--from-phase desktop` left it out.
    def ordered_phases : Array(Phase)
      remaining = @phases.dup
      resolved = [] of Phase
      resolved_names = Set(String).new

      until remaining.empty?
        ready = remaining.find { |phase| phase.depends_on.all? { |dep| resolved_names.includes?(dep) } }
        unless ready
          raise ConfigError.new("Circular dependency detected among phases: #{remaining.map(&.name).sort!.join(", ")}")
        end
        resolved << ready
        resolved_names << ready.name
        remaining.delete(ready)
      end

      resolved
    end
  end
end
