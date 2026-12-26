module Fluxion::CLI
  # How an apply gets root: working out whether it will need it, asking sudo
  # once before anything changes, and explaining the ways that can go wrong.
  #
  # The including command supplies `deps`, `@error_output` and
  # `watch_interrupts`.
  module ApplyPrivileges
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
  end
end
