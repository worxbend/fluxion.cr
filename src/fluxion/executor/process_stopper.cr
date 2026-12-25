module Fluxion::Executor
  # Stops a command Fluxion started, and everything that command started.
  #
  # Three requests, each given time to work before the next:
  #
  # 1. SIGINT, what Ctrl-C would have sent. It comes first because it is the
  #    signal package managers clean up on: measured on CachyOS, `pacman`
  #    killed with SIGTERM while downloading leaves `/var/lib/pacman/db.lck`
  #    behind and every later pacman fails on it, while SIGINT makes it roll
  #    back and remove the lock.
  # 2. SIGTERM, for whatever ignores SIGINT — a job a script put in the
  #    background has it ignored by the shell.
  # 3. SIGKILL.
  #
  # Each goes to every process of the tree. `sudo` itself stays signalable by
  # the user who started it and passes INT and TERM on to its command, but not
  # to that command's children and never KILL, so whatever the kernel refuses
  # to let this user signal — processes that are root's by now — is signalled
  # through `sudo -n kill` instead. That works for as long as the run's sudo
  # session does, which is as long as the run.
  class ProcessStopper
    INTERRUPT_GRACE = 5.seconds

    # A package manager that was interrupted mid-transaction finishes the
    # package it is on before it exits. Cutting that short is what leaves a
    # half-installed package, so it is given far longer than anything else.
    TRANSACTION_GRACE = 60.seconds

    TERMINATE_GRACE = 5.seconds
    KILL_GRACE      = 5.seconds

    POLL = 25.milliseconds

    def initialize(@tree : ProcessTree, @interrupt_grace : Time::Span = INTERRUPT_GRACE,
                   @terminate_grace : Time::Span = TERMINATE_GRACE)
    end

    # `group` says the command leads a process group of its own (see
    # `ProcessGroup`), whose members are then stopped with it.
    def self.for(pid : Int64, argv : Array(String), group : Bool = false) : ProcessStopper
      new(ProcessTree.of(pid, group: group), interrupt_grace(argv))
    end

    def self.interrupt_grace(argv : Array(String)) : Time::Span
      LockWaitingRunner.lock_messages(argv) ? TRANSACTION_GRACE : INTERRUPT_GRACE
    end

    # Returns what could not be stopped; empty when everything is gone.
    def stop : Array(ProcessTree::Member)
      return no_survivors if ask(Signal::INT, @interrupt_grace)
      return no_survivors if ask(Signal::TERM, @terminate_grace)
      return no_survivors if ask(Signal::KILL, KILL_GRACE)
      @tree.survivors
    end

    # True when everything was gone before `grace` ran out.
    private def ask(signal : Signal, grace : Time::Span) : Bool
      # Taken again each time: a process forked since the last signal would
      # otherwise outlive this one too.
      @tree.refresh
      signal_as_root(signal, @tree.signal(signal))
      # Whatever is stopped — waiting for a terminal it was never going to
      # get — only sees the signal once it runs again, and would otherwise
      # sit out both graces to be killed at the end of them.
      @tree.wake unless signal.kill?
      wait(grace)
    end

    private def wait(grace : Time::Span) : Bool
      deadline = Time.instant + grace
      loop do
        return true if @tree.gone?
        return false if Time.instant >= deadline
        sleep POLL
      end
    end

    private def signal_as_root(signal : Signal, members : Array(ProcessTree::Member)) : Nil
      return if members.empty?

      argv = Sudo.for_effect(["sudo", "kill", "-#{signal}"] + members.map(&.pid.to_s))
      Process.run(argv.first, argv[1..], input: Process::Redirect::Close,
        output: Process::Redirect::Close, error: Process::Redirect::Close)
    rescue Error | File::Error | RuntimeError
      # No sudo, or no session to use it with. The survivors are reported by
      # the caller either way; there is nothing more an ordinary user can do.
    end

    private def no_survivors : Array(ProcessTree::Member)
      [] of ProcessTree::Member
    end
  end
end
