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
      "fluxion apply [-c FILE] [--dry-run] [--force] [--phase NAME] [--yes] [--format text|json|ndjson]"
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
    @allow_root = false
    @format = Format::Text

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
      parser.on("--allow-root", "Apply to root's own account when run as root") { @allow_root = true }
      format_option(parser, [Format::Text, Format::Json, Format::Ndjson]) { |value| @format = value }
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      profile = load_profile
      require_known_phases(profile)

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

      refuse_root unless options.read_only?

      refuse_foreign_steps(profile) unless options.read_only? || @allow_foreign

      # Before the selector and the password prompt: a second apply of the
      # same profile should hear that it is the second one first.
      state_lock = options.read_only? ? State::Store::Lock.new : deps.store.lock(options.profile_name)
      begin
        execute(profile, options, arguments)
      ensure
        state_lock.release
      end
    end

    private def execute(profile : Profile, options : Executor::RunOptions, arguments : Array(String)) : ExitCode
      # The TUI needs a real terminal on both ends. In CI, a pipe, or a build
      # tool it is not available regardless of the flag, so a run never blocks
      # on a UI nobody can see. Decided before the handler is installed, because
      # what an interrupt may print depends on who owns the screen.
      # A machine-readable run is by definition not one somebody is watching.
      use_tui = @format.text? && @globals.use_tui? && TUI::App.available?

      cancellation = CancellationSignal.new
      watch_interrupts(cancellation, use_tui)
      observation = RunObservation.new(profile, @globals.resolved_config_path, options, arguments)
      orchestrator = ObservedOrchestrator.new(deps.runner, state: deps.store, host: deps.host_facts)
      orchestrator.observers = observation.observers
      # A preview looks as root only where that needs no password, like any
      # report. A live run looks as root once it holds a credential, which
      # `acquire_privileges` says.
      orchestrator.probes.privilege = -> { passwordless_sudo? } if options.read_only?

      if use_tui
        return run_with_tui(profile, options, orchestrator, cancellation, observation)
      end

      header(profile, options) if @format.text?
      session = begin
        require_approval(profile, options, orchestrator)
        acquire_privileges(profile, options, orchestrator, cancellation, tui: false)
      rescue error : Failure
        # Nothing ran, so the log would be a header and nothing else.
        observation.discard
        raise error
      end

      summary = begin
        case @format
        when .json?   then orchestrator.run(profile, options, NullExecutionListener.new, cancellation)
        when .ndjson? then orchestrator.run(profile, options, RunJson::EventStream.new(@output), cancellation)
        else               run_plain(profile, options, orchestrator, cancellation)
        end
      ensure
        session.try(&.stop)
      end
      explain_lost_session(session, summary)
      explain_unforeseen_sudo(session, profile, options, observation.record, summary)

      code = exit_code_for(summary, cancellation, options.read_only?)
      conclude(observation, summary, code)
      code
    end

    private def run_plain(profile : Profile, options : Executor::RunOptions,
                          orchestrator : Executor::Orchestrator,
                          cancellation : CancellationSignal) : Executor::RunSummary
      # A preview always shows what it was told: the only output a dry run
      # produces is a delegated tool's own plan, and that plan is the preview.
      reporter = Reporter.new(@output, @stream_output || options.read_only?)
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
        resume_hint(summary, outcome.read_only)
      end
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

    # How to carry on after a run that stopped before the end: a checkpoint,
    # a logout, Ctrl-C.
    #
    # The profile's own messages say "run the resume command printed by
    # Fluxion", and nothing was printed. There is no separate resume mode to
    # name — a second apply skips what is done and passes the checkpoint — so
    # the command is the one that was run, spelled out so it can be pasted
    # after a logout, from any directory.
    private def resume_hint(summary : Executor::RunSummary, read_only : Bool) : Nil
      return if read_only || !summary.resumable?

      puts "#{Style.bold("Resume with:")} #{Process.quote(resume_command)}"
      puts Style.dim("  What is already done is skipped.")
    end

    # Every flag that decides what runs, or whether the run is allowed at
    # all. Without `--phase` the pasted command applied the whole profile
    # where one phase had been chosen; without `--allow-root` or
    # `--allow-foreign-steps` it was refused.
    #
    # `--force` is left out on purpose: it runs everything again, and a
    # resume is for the part that is not done.
    private def resume_command : Array(String)
      command = ["fluxion", "apply"]
      @globals.resolved_config_paths.each { |path| command << "-c" << File.expand_path(path) }
      @only_phases.each { |phase| command << "--phase=#{phase}" }
      @from_phase.try { |phase| command << "--from-phase=#{phase}" }
      command << "--yes" if @approved
      command << "--re-probe" if @reprobe
      @profile_name.try { |name| command << "--profile=#{name}" }
      command << "--allow-root" if @allow_root
      command << "--allow-foreign-steps" if @allow_foreign
      command << "--show-output" if @stream_output
      command << "--no-tui" if @globals.no_tui?
      command
    end

    # A live run as root has no way to drop back to the user's account for the
    # steps that must not be root-owned — dotfiles, shells, toolchains — so by
    # default it is refused rather than producing a half-root home directory.
    #
    # Two different situations hide behind uid 0, and they get different
    # answers. `sudo fluxion apply` is a mistake: the user wanted their own
    # account set up and would get root's, with `HOME` and the target user
    # pointing at different people. A real root login — a container build, a
    # fresh install before any user exists — can mean it, and `--allow-root`
    # is how it says so; everything then applies to root, and nothing goes
    # through sudo.
    private def refuse_root : Nil
      return unless Host.root?

      invoker = ENV["SUDO_USER"]?
      if invoker && !invoker.empty? && invoker != "root"
        raise Failure.invalid_input(
          "Refusing to apply through sudo: that would set up root's account, not #{invoker}'s. " \
          "Run `fluxion apply` as #{invoker}; it asks sudo for the password itself, once, when a step needs root.")
      end
      return if @allow_root

      raise Failure.invalid_input(
        "Refusing to apply as root: every user-level step (dotfiles, shell, toolchains) would land in root's account. " \
        "Run fluxion as your own user and let it use sudo for the steps that need root, " \
        "or pass --allow-root to apply this profile to root itself.")
    end

    # Gets the run its sudo credential before anything is changed, and returns
    # the session keeping it alive — nil when the run needs none.
    #
    # `policy.requireSudo` overrides what the steps say in both directions:
    # `true` asks even when no step visibly needs root (a script that calls
    # sudo somewhere this cannot see), `false` never asks and leaves each
    # `sudo -n` to succeed or fail by the sudoers rules alone — for an account
    # whose NOPASSWD rules cover exactly the commands the profile runs.
    private def acquire_privileges(profile : Profile, options : Executor::RunOptions,
                                   orchestrator : Executor::Orchestrator,
                                   cancellation : CancellationSignal, tui : Bool) : Executor::SudoSession?
      return if options.read_only? || Host.root? || profile.policy.require_sudo == false

      requirement = root_requirement(profile, options, orchestrator)
      return unless requirement.needed? || profile.policy.require_sudo == true

      interrupted = false
      # Ctrl-C at the prompt reaches sudo as well, which gives up by itself.
      # All that is left to do here is remember it, so the run ends as
      # "cancelled" rather than "wrong password".
      Process.on_terminate { |_reason| interrupted = true }
      session = Executor::SudoSession.new(deps.sudo,
        before_prompt: -> { announce_prompt(requirement) },
        interrupted: -> { interrupted })
      begin
        session.acquire
      rescue error : Executor::SudoSession::Unavailable
        raise privilege_failure(error, requirement)
      ensure
        watch_interrupts(cancellation, tui)
      end
      # With a credential in hand the run may look at what only root can
      # see; until here nothing has gone near sudo to find out.
      orchestrator.probes.privileged = true
      session
    end

    # Refuses, before anything runs, a run that would reach a `confirm` item
    # without `--yes` and fail there. Exit 2: nothing ran, and the fix is on
    # the command line.
    private def require_approval(profile : Profile, options : Executor::RunOptions,
                                 orchestrator : Executor::Orchestrator) : Nil
      waiting = orchestrator.awaiting_approval(profile, options)
      return if waiting.empty?

      raise Failure.invalid_input(
        "#{Text.pluralize(waiting.size, "item")} #{waiting.size == 1 ? "declares" : "declare"} `confirm` " \
        "and #{waiting.size == 1 ? "runs" : "run"} only with --yes: #{waiting.join(", ")}\n" \
        "Nothing was changed. Look at what #{waiting.size == 1 ? "it does" : "they do"} (fluxion dry-run), " \
        "then run again with --yes — or leave #{waiting.size == 1 ? "its" : "their"} phase out with --phase.")
    end

    # A profile with nothing left to do as root should not ask for a password
    # just to find that out. Where the run is going to skip what the host or
    # its own record calls done, the same evidence decides here — but only
    # once it is known that sudo would actually ask, so a passwordless account
    # pays nothing for it.
    private def root_requirement(profile : Profile, options : Executor::RunOptions,
                                 orchestrator : Executor::Orchestrator) : Executor::RootRequirement
      steps = profile.source_setups.map(&.step) +
              orchestrator.selected_phases(profile, options).flat_map(&.steps)
      declared = Executor::RootRequirement.of(steps, orchestrator.executors)
      return declared if !declared.needed? || !options.mode.probes? || deps.sudo.ready?

      pending = orchestrator.pending(options)
      Executor::RootRequirement.of(steps, orchestrator.executors) { |item| pending.call(item) }
    end

    # sudo's own "a password is required" on a step in the middle of a run
    # that asked for the password at the start reads like Fluxion never
    # asked. When the session was lost on the way, the run says that.
    private def explain_lost_session(session : Executor::SudoSession?, summary : Executor::RunSummary) : Nil
      return if session.nil? || !session.lost? || summary.ok?

      summary.warn("The sudo session ended during the run: sudo refused to renew the credential " \
                   "(a sudoers policy, `sudo -k` from another shell, or the machine was suspended). " \
                   "Steps that needed root after that failed with \"a password is required\"; " \
                   "run again to finish them.")
    end

    # sudo saying it needs a password, or a terminal to ask on.
    SUDO_WANTED_A_PASSWORD = /sudo: a (?:password|terminal) is required/

    # What to do about a step that reached for sudo when the run had not
    # asked for the password, because nothing Fluxion reads showed that the
    # step needs root: a script fetched and run by another, a `sudo` put
    # together at run time. On a terminal such a command stops at its own
    # prompt and is ended with the reason; without one sudo just fails, and
    # its one line says nothing about how to have the password asked for.
    private def explain_unforeseen_sudo(session : Executor::SudoSession?, profile : Profile,
                                        options : Executor::RunOptions, record : RunRecord,
                                        summary : Executor::RunSummary) : Nil
      # With a session the password was asked for; without one on purpose
      # (`requireSudo: false`) the sudoers rules were meant to decide.
      return if session || options.read_only? || Host.root? || profile.policy.require_sudo == false

      missed = record.failures.select do |entry|
        entry.result.as(StepResult::Failure).error_message.matches?(SUDO_WANTED_A_PASSWORD) ||
          entry.output_tail.any?(&.matches?(SUDO_WANTED_A_PASSWORD))
      end
      return if missed.empty?

      summary.warn("sudo wanted a password in #{missed.map { |entry| "#{entry.step}/#{entry.key}" }.join(", ")}, " \
                   "and this run had not asked for one: nothing in the profile shows that " \
                   "#{missed.size == 1 ? "it needs" : "they need"} root. Give the item `sudo: true`, or set " \
                   "spec.policy.requireSudo: true, and the password is asked for once, before the run starts.")
    end

    # On stderr: it has to be read by the person at the terminal even when
    # stdout is going to a file.
    private def announce_prompt(requirement : Executor::RootRequirement) : Nil
      @error_output.puts "#{Style.bold_yellow(needing_root(requirement))}."
      @error_output.puts "sudo will ask for your password once. Fluxion never sees it, " \
                         "and keeps the sudo session alive until the run ends."
      @error_output.flush
    end

    private def privilege_failure(error : Executor::SudoSession::Unavailable,
                                  requirement : Executor::RootRequirement) : Failure
      message = "#{error.message} Nothing was changed."
      return Failure.new(ExitCode::Cancelled, message) if error.refusal.cancelled?

      Failure.new(ExitCode::PrivilegeError, "#{needing_root(requirement)}, but #{message}")
    end

    NAMED_STEPS = 3

    private def needing_root(requirement : Executor::RootRequirement) : String
      steps = requirement.steps
      return "This profile asks for sudo up front (policy.requireSudo)" if steps.empty?

      named = steps.first(NAMED_STEPS).join(", ")
      more = steps.size - NAMED_STEPS
      named += " and #{more} more" if more > 0
      "#{steps.size} #{Text.singular_or_plural(steps.size, "step")} #{steps.size == 1 ? "needs" : "need"} root (#{named})"
    end

    private def run_with_tui(profile : Profile, options : Executor::RunOptions,
                             orchestrator : Executor::Orchestrator,
                             cancellation : CancellationSignal,
                             observation : RunObservation) : ExitCode
      # What a previous run of this profile already finished, so the selector
      # can offer to skip it. Read here rather than inside the UI because the
      # state store is a dependency of the command, and the TUI should not have
      # to know where state lives.
      # The selector offers what `--phase` and `--from-phase` left in the
      # run. It used to list the whole profile with everything ticked, and
      # the run view counted its progress against all of it, while the run
      # itself did one phase.
      profile = profile.restricted_to(orchestrator.selected_phases(profile, options)) if options.partial?
      resume = TUI::Resume.load(deps.store, profile, options.profile_name)

      # After the selector, because what needs root is decided by what was
      # selected; before the run screen, because sudo needs the terminal the
      # way a shell has it to ask for a password.
      session = nil.as(Executor::SudoSession?)
      authorize = ->(selected : Profile, narrowed : Executor::RunOptions) do
        session = begin
          require_approval(selected, narrowed, orchestrator)
          acquire_privileges(selected, narrowed, orchestrator, cancellation, tui: true)
        rescue error : Failure
          # As on the plain path: nothing ran, so the log would be a header
          # and nothing else.
          observation.discard
          raise error
        end
        nil
      end

      outcome = begin
        TUI::App.new(profile, options, resume).run(orchestrator, cancellation, authorize)
      ensure
        session.try(&.stop)
      end
      # Nil means the user backed out of the selector, which is a decision
      # rather than a failure.
      unless outcome
        observation.discard
        return ExitCode::Success
      end

      explain_lost_session(session, outcome.summary)
      explain_unforeseen_sudo(session, profile, options, observation.record, outcome.summary)
      code = exit_code_for(outcome.summary, cancellation, options.read_only?)
      # The alternate screen has just closed and taken everything with it.
      # What failed, where the full output is and what to do next go on the
      # normal screen.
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

    # Three interrupts, each less patient than the one before; see
    # `InterruptLadder` for which press does what.
    #
    # The second stops the command that is running — an item can be a
    # forty-minute build, and "after the current step" is then no answer —
    # but stops it properly: interrupted the way Ctrl-C would, given time to
    # clean up, its children with it, so no pacman is left behind holding the
    # database lock. The run then ends through the same clean path as the
    # first.
    #
    # Installed more than once in a run — the sudo prompt borrows the signal
    # while it is up — so the signal object is the caller's, not made here.
    private def watch_interrupts(signal : CancellationSignal, tui : Bool) : Nil
      ladder = InterruptLadder.new

      Process.on_terminate do |_reason|
        case ladder.press(first: signal.cancel, running: Executor::SystemShellRunner.running?)
        in .stop_after_item?
          # Silent under the TUI. The screen belongs to the alternate buffer,
          # and writing to stderr from a signal fiber punches a hole in it that
          # the next diffed frame never repairs — the renderer only rewrites
          # cells it knows changed. `ExecutionScreen`'s footer says the same
          # thing, in a place the renderer owns.
          next if tui

          @error_output.puts
          @error_output.puts Style.bold_yellow(
            "Stopping after the current step; press Ctrl-C again to interrupt it.")
        in .stop_command?
          @error_output.puts Style.bold_yellow("Interrupting the running command…") unless tui
          # On a fiber of its own: stopping waits for the command to go, and a
          # handler that waits would hold back the next interrupt.
          spawn { Executor::SystemShellRunner.stop_running }
        in .wait?
          @error_output.puts Style.bold_yellow("Stopping; press Ctrl-C again to exit at once.") unless tui
        in .exit?
          @error_output.puts Style.red("Interrupted.") unless tui
          exit ExitCode::Cancelled.value
        end
      end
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

  # What each Ctrl-C of a run asks for.
  #
  # The first: stop after the current item. The second: stop the command
  # that item is running. The third: exit, now.
  #
  # The second used to be "exit, now" whenever it found no command running —
  # between two commands of one item, between a probe and the install it
  # leads to. The run was by then a moment from stopping cleanly, and was
  # ended outside that path instead: no summary, no resume hint, the run log
  # left without its last line. Such a press now waits for the clean stop it
  # was about to get; pressing again still exits, or stops a command that
  # has started since.
  class InterruptLadder
    enum Step
      StopAfterItem
      StopCommand
      Wait
      Exit
    end

    @stopped_command = false
    @waited = false

    # `first` is whether this press is the one that cancelled the run;
    # `running`, whether a command is in flight right now.
    def press(first : Bool, running : Bool) : Step
      return Step::StopAfterItem if first

      if running && !@stopped_command
        @stopped_command = true
        Step::StopCommand
      elsif @stopped_command || @waited
        Step::Exit
      else
        @waited = true
        Step::Wait
      end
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
