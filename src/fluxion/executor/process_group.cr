lib LibC
  fun setpgid(pid : PidT, pgid : PidT) : Int
end

module Fluxion::Executor
  # Gives each unprivileged command a process group of its own, so giving up
  # on it can stop everything it started.
  #
  # A timed-out `bash -lc 'cargo install …'` used to lose only bash: cargo and
  # rustc kept running, holding the build lock, while Fluxion reported the
  # step as stopped. A group is what `kill` can address as a whole, and unlike
  # a walk over `/proc` it still holds the grandchildren whose parent has
  # already exited.
  #
  # Crystal's `Process.new` cannot set a group, and the parent cannot do it
  # afterwards — `setpgid` on a child that has already called `exec` is
  # refused with EACCES. So the child does it to itself: the command is
  # started as `fluxion <MARKER> <argv>`, and `exec_if_requested`, the first
  # thing `main` calls, moves into a new group and then replaces itself with
  # the real command. The pid does not change, so the pid the runner holds is
  # also the group id.
  #
  # A group, not a session (`setsid`): a new session has no controlling
  # terminal, and sudo's default per-terminal credential cache would then not
  # recognise the ticket the run acquired up front, so a script that calls
  # `sudo` itself would start failing.
  #
  # Commands that go through `sudo` are left alone: on a terminal sudo runs
  # its command in a session of its own, so the group would hold sudo and
  # nothing else. They are stopped through `ProcessTree`, which is also what
  # walks this group when the time comes — `ProcessStopper` does the
  # signalling for both, so the order (interrupt, terminate, kill) is one.
  module ProcessGroup
    extend self

    MARKER = "__fluxion-run-in-own-process-group"

    # Whether the running executable answers to `MARKER`. Only the real binary
    # does; the spec runner is some other program and has to fall back to
    # signalling the one process.
    class_property? enabled : Bool = false

    @@tracked = Set(Int64).new
    @@exit_hook_installed = false

    # Called by `main` before anything else. Returns when this is an ordinary
    # invocation; otherwise never returns.
    def exec_if_requested(arguments : Array(String)) : Nil
      return unless arguments.first? == MARKER
      exit 127 if arguments.size < 2

      LibC.setpgid(0, 0)
      # The Crystal runtime ignores SIGPIPE, and an ignored signal survives
      # exec where a handler does not. Inherited, it turns the ordinary end
      # of `yes | head -1` — the writer killed by the signal, quietly — into
      # "write error: Broken pipe" and exit 1, which fails any script under
      # `set -o pipefail` that runs fine from a shell.
      Signal::PIPE.reset
      Process.exec(arguments[1], arguments[2..])
    rescue error : File::Error | RuntimeError
      STDERR.puts "Failed to start process: #{arguments[1]?}: #{error.message}"
      exit 127
    end

    # The argv prefix that starts a command in its own group, or nil when this
    # executable cannot do that.
    def launcher : Array(String)?
      return unless enabled?
      Process.executable_path.try { |path| [path, MARKER] }
    end

    # Signals every process in the group `pid` leads.
    def signal(pid : Int64, signal : Signal) : Nil
      Process.signal(signal, -pid)
    rescue RuntimeError
      # The group is already empty.
    end

    # Remembers a running group so a hard exit — the second Ctrl-C — takes it
    # down as well. Out of the terminal's foreground group, these children no
    # longer receive the terminal's own SIGINT, and without this they would
    # outlive the Fluxion that started them.
    def track(pid : Int64) : Nil
      install_exit_hook
      @@tracked << pid
    end

    def untrack(pid : Int64) : Nil
      @@tracked.delete(pid)
    end

    private def install_exit_hook : Nil
      return if @@exit_hook_installed
      @@exit_hook_installed = true
      at_exit { @@tracked.each { |pid| signal(pid, Signal::TERM) } }
    end
  end
end
