module Fluxion::CLI
  # `fluxion apply` — execute a profile.
  #
  # `dry-run` is the same traversal with mutation switched off, which is what
  # makes the preview trustworthy: it exercises the same ordering, the same
  # skip decisions, and the same command construction as the real run.
  class ApplyCommand < Command
    def name : String
      "apply"
    end

    def summary : String
      "Apply a bootstrap profile"
    end

    def usage : String
      "fluxion apply [-c FILE] [--dry-run] [--phase NAME] [--yes] [--format text|json|ndjson]"
    end

    # Runs with mutation disabled regardless of flags.
    property? forced_dry_run : Bool = false

    @dry_run = false
    @probe_only = false
    @skip_installed = false
    @reprobe = false
    @approved = false
    @stream_output = false
    @only_phases = [] of String
    @from_phase : String?
    @profile_name = "default"
    @format = Format::Text

    def register(parser : OptionParser) : Nil
      parser.on("--dry-run", "Show what would happen without changing anything") { @dry_run = true }
      parser.on("--phase=NAME", "Run only these phases (repeatable, or comma-separated)") do |value|
        @only_phases.concat(value.split(',').map(&.strip).reject(&.empty?))
      end
      parser.on("--from-phase=NAME", "Start from this phase, skipping earlier ones") { |value| @from_phase = value }
      parser.on("-y", "--yes", "Approve items that declared confirm") { @approved = true }
      parser.on("--skip-already-installed", "Skip work state or a probe says is done") { @skip_installed = true }
      parser.on("--re-probe", "Ignore saved state and trust only live probes") { @reprobe = true }
      parser.on("--probe-only", "Probe without installing anything") { @probe_only = true }
      parser.on("--show-output", "Echo each command's own output") { @stream_output = true }
      parser.on("--profile=NAME", "State profile name [default: default]") { |value| @profile_name = value }
      format_option(parser, [Format::Text, Format::Json, Format::Ndjson]) { |value| @format = value }
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      profile = load_profile
      require_known_phases(profile)

      dry_run = @dry_run || @forced_dry_run || (profile.policy.dry_run == true)
      options = Executor::RunOptions.new(
        mode: Executor::RunMode.from_options(@skip_installed, @reprobe),
        dry_run: dry_run,
        probe_only: @probe_only,
        approved: @approved,
        only_phases: @only_phases,
        from_phase: @from_phase,
        profile_name: @profile_name,
      )

      # A run that mutates the host as root has no way to drop back to the
      # user's account for the steps that must not be root-owned, so it is
      # refused rather than producing a half-root home directory.
      if !options.read_only? && Host.root?
        raise Failure.external(
          "Refusing to apply as root: run as your own user and let Fluxion escalate per step")
      end

      # The TUI needs a real terminal on both ends. In CI, a pipe, or a build
      # tool it is not available regardless of the flag, so a run never blocks
      # on a UI nobody can see. Decided before the handler is installed, because
      # what an interrupt may print depends on who owns the screen.
      # A machine-readable run is by definition not one somebody is watching.
      use_tui = @format.text? && @globals.use_tui? && TUI::App.available?

      cancellation = install_interrupt_handler(use_tui)
      observation = RunObservation.new(profile, @globals.resolved_config_path, options, arguments)
      orchestrator = ObservedOrchestrator.new(deps.runner, state: deps.store)
      orchestrator.observers = observation.observers

      if use_tui
        return run_with_tui(profile, options, orchestrator, cancellation, observation)
      end

      summary = case @format
                when .json?   then orchestrator.run(profile, options, NullExecutionListener.new, cancellation)
                when .ndjson? then orchestrator.run(profile, options, RunJson::EventStream.new(@output), cancellation)
                else               run_plain(profile, options, orchestrator, cancellation)
                end

      code = exit_code_for(summary, cancellation, options.read_only?)
      conclude(observation, summary, code)
      code
    end

    private def run_plain(profile : Profile, options : Executor::RunOptions,
                          orchestrator : Executor::Orchestrator,
                          cancellation : CancellationSignal) : Executor::RunSummary
      header(profile, options)
      reporter = Reporter.new(@output, @stream_output)
      summary = orchestrator.run(profile, options, reporter, cancellation)
      reporter.close
      summary
    end

    # Writes the end of the run in the format that was asked for, and closes
    # the log.
    private def conclude(observation : RunObservation, summary : Executor::RunSummary,
                         code : ExitCode, after_tui : Bool = false) : Nil
      outcome = observation.finish(summary, code)
      case @format
      when .json?   then puts RunJson.document(outcome, observation.record.items)
      when .ndjson? then RunJson::EventStream.new(@output).finish(outcome)
      else
        observation.report(summary).print(@output, details: after_tui, verbose: @globals.verbose?)
      end
    end

    private def run_with_tui(profile : Profile, options : Executor::RunOptions,
                             orchestrator : Executor::Orchestrator,
                             cancellation : CancellationSignal,
                             observation : RunObservation) : ExitCode
      # What a previous run of this profile already finished, so the selector
      # can offer to skip it. Read here rather than inside the UI because the
      # state store is a dependency of the command, and the TUI should not have
      # to know where state lives.
      resume = TUI::Resume.load(deps.store, profile, options.profile_name)

      outcome = TUI::App.new(profile, options, resume).run(orchestrator, cancellation)
      # Nil means the user backed out of the selector, which is a decision
      # rather than a failure.
      unless outcome
        observation.discard
        return ExitCode::Success
      end

      code = exit_code_for(outcome.summary, cancellation, options.read_only?)
      # The alternate screen has just closed and taken everything with it.
      # What failed, and where the full output is, goes on the normal screen.
      conclude(observation, outcome.summary, code, after_tui: true)
      code
    end

    # `--phase` and `--from-phase` naming a phase the profile does not have is
    # a mistyped argument, which is exit 2 — the orchestrator's own check
    # reports it as a failed dependency (5), as though a package manager had
    # let the run down.
    private def require_known_phases(profile : Profile) : Nil
      unknown = (@only_phases + [@from_phase].compact).reject { |name| profile.phase?(name) }
      return if unknown.empty?

      raise Failure.invalid_input(
        "Unknown #{Text.singular_or_plural(unknown.size, "phase")}: #{unknown.join(", ")}. " \
        "This profile has: #{profile.phases.map(&.name).join(", ")}")
    end

    private def header(profile : Profile, options : Executor::RunOptions) : Nil
      mode = if options.probe_only?
               Style.cyan("probe-only")
             elsif options.dry_run?
               Style.cyan("dry-run")
             else
               Style.bold_yellow("live")
             end

      puts "#{Style.bold("Fluxion")} #{Style.dim("·")} #{profile.name} #{Style.dim("·")} #{mode}"
      puts "#{Style.dim("Target:")} #{profile.target}   #{Style.dim("Host:")} #{deps.host_facts}"
      puts
    end

    # The first interrupt asks for a clean stop at the next item boundary; the
    # second gives up on that and exits, because a user pressing Ctrl-C twice
    # has stopped caring about a tidy shutdown.
    private def install_interrupt_handler(tui : Bool = false) : CancellationSignal
      signal = CancellationSignal.new

      Process.on_terminate do |_reason|
        if signal.cancel
          # Silent under the TUI. The screen belongs to the alternate buffer,
          # and writing to stderr from a signal fiber punches a hole in it that
          # the next diffed frame never repairs — the renderer only rewrites
          # cells it knows changed. `ExecutionScreen`'s footer says the same
          # thing, in a place the renderer owns.
          next if tui

          @error_output.puts
          @error_output.puts Style.bold_yellow(
            "Stopping after the current step; press Ctrl-C again to quit now.")
        else
          @error_output.puts Style.red("Interrupted.") unless tui
          exit ExitCode::Cancelled.value
        end
      end

      signal
    end

    private def exit_code_for(summary : Executor::RunSummary, cancellation : CancellationSignal,
                              read_only : Bool = false) : ExitCode
      return ExitCode::Cancelled if cancellation.cancelled?
      # A failure outranks a checkpoint. 75 means "log out and carry on", and
      # a wrapper that did so after a run whose packages failed before the
      # checkpoint would continue over a broken base.
      return ExitCode::ExternalDependencyError unless summary.ok?
      # A preview never pauses. Reporting 75 for one would tell a script the
      # run stopped at a checkpoint when nothing ran at all.
      return paused_code(summary) if summary.paused > 0 && !read_only
      return ExitCode::Paused if summary.logout_required? && !read_only
      ExitCode::Success
    end

    # A checkpoint may name its own code — `interrupt.exitCode`, range-checked
    # by the parser and documented in both the schema and the ExitCode table.
    # Branching on a custom code is the only reason to declare one, so ignoring
    # it made the feature look present and do nothing.
    private def paused_code(summary : Executor::RunSummary) : ExitCode
      declared = summary.paused_exit_code
      return ExitCode::Paused unless declared
      ExitCode.from_value?(declared) || ExitCode.new(declared)
    end
  end

  # `fluxion dry-run` — apply with mutation switched off.
  #
  # A separate command rather than a flag alias because it is the one people
  # reach for first, and it should be impossible to turn into a real run by
  # editing a single character of a shell history entry.
  class DryRunCommand < ApplyCommand
    def name : String
      "dry-run"
    end

    def summary : String
      "Show what would be executed without making any changes"
    end

    def usage : String
      "fluxion dry-run [-c FILE] [--phase NAME] [--format text|json|ndjson]"
    end

    def initialize(globals : GlobalOptions = GlobalOptions.new,
                   output : IO = STDOUT,
                   error_output : IO = STDERR,
                   deps : Deps = Deps.new)
      super
      self.forced_dry_run = true
    end
  end
end
