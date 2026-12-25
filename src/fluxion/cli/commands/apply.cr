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
      "fluxion apply [-c FILE] [--dry-run] [--force] [--phase NAME] [--yes]"
    end

    # Runs with mutation disabled regardless of flags.
    property? forced_dry_run : Bool = false

    @dry_run = false
    @probe_only = false
    @force = false
    @reprobe = false
    @approved = false
    @stream_output = false
    @only_phases = [] of String
    @from_phase : String?
    @profile_name : String?
    @allow_foreign = false

    def register(parser : OptionParser) : Nil
      parser.on("--dry-run", "Show what would happen without changing anything") { @dry_run = true }
      parser.on("--phase=NAME", "Run only these phases (repeatable, or comma-separated)") do |value|
        @only_phases.concat(value.split(',').map(&.strip).reject(&.empty?))
      end
      parser.on("--from-phase=NAME", "Start from this phase, skipping earlier ones") { |value| @from_phase = value }
      parser.on("-y", "--yes", "Approve items that declared confirm") { @approved = true }
      parser.on("--force", "Run every item, without asking the host or state whether it is done") { @force = true }
      parser.on("--re-probe", "Ignore saved state: items with no probe run again") { @reprobe = true }
      parser.on("--probe-only", "Probe and report without changing anything (same as --dry-run)") { @probe_only = true }
      # What apply does anyway, since skipping what is already there became
      # the default. Still accepted, so the scripts that pass it keep working.
      parser.on("--skip-already-installed", "Deprecated: this is the default") { }
      parser.on("--show-output", "Echo each command's own output") { @stream_output = true }
      parser.on("--profile=NAME", "State name [default: the profile's metadata.name]") { |value| @profile_name = value }
      parser.on("--allow-foreign-steps", "Run steps whose package manager this host does not use") { @allow_foreign = true }
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      profile = load_profile

      if @force && @reprobe
        raise Failure.invalid_input("--force runs everything and --re-probe asks the host first; choose one")
      end

      dry_run = @dry_run || @forced_dry_run || (profile.policy.dry_run == true)
      options = Executor::RunOptions.new(
        mode: Executor::RunMode.from_options(@force, @reprobe),
        dry_run: dry_run,
        probe_only: @probe_only,
        approved: @approved,
        only_phases: @only_phases,
        from_phase: @from_phase,
        profile_name: state_name(@profile_name, profile),
      )

      # A run that mutates the host as root has no way to drop back to the
      # user's account for the steps that must not be root-owned, so it is
      # refused rather than producing a half-root home directory.
      if !options.read_only? && Host.root?
        raise Failure.external(
          "Refusing to apply as root: run as your own user and let Fluxion escalate per step")
      end

      refuse_foreign_steps(profile) unless options.read_only? || @allow_foreign

      # The TUI needs a real terminal on both ends. In CI, a pipe, or a build
      # tool it is not available regardless of the flag, so a run never blocks
      # on a UI nobody can see. Decided before the handler is installed, because
      # what an interrupt may print depends on who owns the screen.
      use_tui = @globals.use_tui? && TUI::App.available?

      cancellation = install_interrupt_handler(use_tui)
      orchestrator = Executor::Orchestrator.new(
        deps.runner,
        state: deps.store,
        host: deps.host_facts,
      )

      if use_tui
        return run_with_tui(profile, options, orchestrator, cancellation)
      end

      header(profile, options)
      reporter = Reporter.new(@output, @stream_output)
      summary = run_profile(orchestrator, profile, options, reporter, cancellation)
      reporter.print_summary(summary)
      resume_hint(summary, options)

      exit_code_for(summary, cancellation, options.read_only?)
    end

    # A profile written for another distribution, applied here by mistake,
    # would otherwise fail one package step after another — and keep going,
    # because package kinds continue on error. Refused before anything runs.
    private def refuse_foreign_steps(profile : Profile) : Nil
      foreign = profile.steps_foreign_to(deps.host_facts)
      return if foreign.empty?

      names = foreign.map { |step| "#{step.name} (#{step.item_package_manager})" }.join(", ")
      raise Failure.configuration(
        "Refusing to apply: this profile targets #{profile.target} but the host is #{deps.host_facts}.\n" \
        "These steps install with a package manager this host does not use: #{names}\n" \
        "Guard them with when: {distribution: ...}, or pass --allow-foreign-steps to run them anyway.")
    end

    # A phase name that matches nothing is the caller's mistake, and the
    # documented exit code for "a selector matching nothing" is 2.
    private def run_profile(orchestrator : Executor::Orchestrator, profile : Profile,
                            options : Executor::RunOptions, listener : ExecutionListener,
                            cancellation : CancellationSignal) : Executor::RunSummary
      orchestrator.run(profile, options, listener, cancellation)
    rescue error : Executor::Orchestrator::UnknownPhaseError
      raise Failure.invalid_input(error.message || "Unknown phase")
    end

    # How to carry on after a run that stopped before the end: a checkpoint,
    # a logout, Ctrl-C.
    #
    # The profile's own messages say "run the resume command printed by
    # Fluxion", and nothing was printed. There is no separate resume mode to
    # name — a second apply skips what is done and passes the checkpoint — so
    # the command is the one that was run, spelled out so it can be pasted
    # after a logout, from any directory.
    private def resume_hint(summary : Executor::RunSummary, options : Executor::RunOptions) : Nil
      return if options.read_only? || !summary.resumable?

      puts "#{Style.bold("Resume with:")} #{Process.quote(resume_command)}"
      puts Style.dim("  What is already done is skipped.")
    end

    private def resume_command : Array(String)
      command = ["fluxion", "apply"]
      @globals.resolved_config_paths.each { |path| command << "-c" << File.expand_path(path) }
      command << "--yes" if @approved
      command << "--re-probe" if @reprobe
      @profile_name.try { |name| command << "--profile=#{name}" }
      command
    end

    private def run_with_tui(profile : Profile, options : Executor::RunOptions,
                             orchestrator : Executor::Orchestrator,
                             cancellation : CancellationSignal) : ExitCode
      # What a previous run of this profile already finished, so the selector
      # can offer to skip it. Read here rather than inside the UI because the
      # state store is a dependency of the command, and the TUI should not have
      # to know where state lives.
      resume = TUI::Resume.load(deps.store, profile, options.profile_name)

      outcome = TUI::App.new(profile, options, resume).run(orchestrator, cancellation)
      # Nil means the user backed out of the selector, which is a decision
      # rather than a failure.
      return ExitCode::Success unless outcome

      # The TUI has left the screen by now, taking everything it showed with
      # it; what the user has to do next is the one thing worth leaving behind.
      outcome.summary.warnings.each { |warning| @error_output.puts Style.bold_yellow("Warning: #{warning}") }
      resume_hint(outcome.summary, options)

      exit_code_for(outcome.summary, cancellation, options.read_only?)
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
      # Before the checkpoint codes. 75 says "stopped where the profile asked,
      # nothing is wrong", and a wrapper acts on it — logs out, runs the next
      # profile. A run in which something failed is not that, wherever it
      # happened to stop.
      return ExitCode::ExternalDependencyError unless summary.ok?
      # A preview never pauses. Reporting 75 for one would tell a script the
      # run stopped at a checkpoint when nothing ran at all.
      return ExitCode::Success if read_only
      return paused_code(summary) if summary.paused > 0
      return ExitCode::Paused if summary.logout_required?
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
      "fluxion dry-run [-c FILE]"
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
