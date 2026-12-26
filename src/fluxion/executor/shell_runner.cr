module Fluxion::Executor
  # Runs processes on behalf of the executors.
  #
  # An interface rather than a concrete class so specs can drive every module
  # executor without spawning anything, and so `plan` and `dry-run` can share
  # the same code path as `apply` while never touching the host.
  abstract class ShellRunner
    # Runs `command`, yielding each output line as it arrives.
    abstract def run(command : Command, &sink : String ->) : ProcessResult

    def run(command : Command) : ProcessResult
      run(command) { }
    end

    # Convenience for probes and one-off checks.
    def capture(argv : Array(String), timeout : Time::Span = 30.seconds) : ProcessResult
      run(Command.new(argv, timeout: timeout))
    end

    # Whether the command exists and can be executed at all.
    def command_exists?(name : String) : Bool
      !resolve_command(name).nil?
    end

    # Why a `when` guard does not hold on `host` right now, or nil when it
    # does (or there is none). Commands are looked up through this runner, so a
    # guard on a tool sees what the run has installed so far.
    def unmet_reason(condition : Condition?, host : HostFacts) : String?
      condition.try(&.unmet_reason(host) { |command| command_exists?(command) })
    end

    # Where the command would be found, or nil. Part of the seam so a caller
    # that needs the path gets it from the same place as the existence check,
    # rather than agreeing with a fake about one and the real host about the
    # other.
    def resolve_command(name : String) : String?
      Host.resolve_command(name)
    end
  end

  # The real runner.
  class SystemShellRunner < ShellRunner
    # Output is captured for failure messages, but a runaway process must not
    # be able to exhaust memory. The head and tail are what a human reads, so
    # the middle is what gets dropped.
    MAX_CAPTURE_HEAD = 256 * 1024
    MAX_CAPTURE_TAIL = 256 * 1024

    # A single line longer than this is almost certainly binary output or an
    # attempt to flood the terminal.
    MAX_LINE_BYTES = 64 * 1024

    TRUNCATED_LINE = "[output line truncated]"

    # Written into the output when the drain below gave up with the pipe still
    # open, so a truncated tail is never mistaken for the end of the story.
    TRUNCATED_DRAIN = "[output truncated: the pipe was still open when the drain budget ran out]"

    # A command in flight: the argv it was started from, and whether it leads
    # a process group of its own.
    private record Running, argv : Array(String), grouped : Bool

    # How a command stopped being waited for.
    private enum Ending
      Exited
      TimedOut
      # Stopped by the kernel for reaching for the terminal; see `await`.
      WantedTerminal
    end

    private record Outcome, ending : Ending, exit_code : Int32 = 0,
      survivors : Array(ProcessTree::Member) = [] of ProcessTree::Member

    # How often a running command is looked at for having been stopped at the
    # terminal, where there is one.
    TERMINAL_WATCH = 1.second

    # Commands in flight, by pid. A class variable rather than runner state
    # because what it mirrors is the process table: `apply` builds one runner,
    # wraps it in others, and an interrupt arrives on a fiber that holds none
    # of them.
    @@running = {} of Int64 => Running

    # Commands being started: forked, not yet in `@@running`. Starting one
    # waits on the child, so an interrupt can arrive in between — and one that
    # found "nothing running" then would let Fluxion exit and leave behind the
    # command that appears a moment later.
    @@starting = 0

    # Stops every command that is running right now, the way a timeout would,
    # and returns once they are gone. The commands' own `run` calls then return
    # with whatever exit status being interrupted gave them.
    #
    # For the second Ctrl-C: the first asks the run to stop after the current
    # item, and an item can be a forty-minute build.
    def self.stop_running : Nil
      patience = Time.instant + STARTING_PATIENCE
      while @@starting > 0 && Time.instant < patience
        sleep 5.milliseconds
      end
      @@running.keys.each { |pid| stop(pid) }
    end

    # How long `stop_running` waits for a command that is being started to
    # appear. Starting one is an exec away; this is a bound, not an estimate.
    STARTING_PATIENCE = 5.seconds

    # Stops one running command and everything it started, and returns what
    # could not be stopped. One way to stop, for a timeout and for an
    # interrupt alike, privileged or not: `ProcessStopper` interrupts first,
    # so a package manager releases its lock, and reaches what became root's
    # through sudo. A command that leads its own group is stopped as that
    # group as well, which still holds the grandchildren whose parent has
    # already exited and a walk from the pid can no longer find.
    protected def self.stop(pid : Int64) : Array(ProcessTree::Member)
      running = @@running[pid]?
      return [] of ProcessTree::Member unless running

      ProcessStopper.for(pid, running.argv, group: running.grouped).stop
    end

    # How long a command stopped at the terminal gets to act on each request
    # to go. It was doing nothing when it was found, so there is no
    # transaction to let it finish — only a prompt to put away.
    STALLED_GRACE = 1.second

    # The same, for a command the kernel has stopped at the terminal.
    protected def self.stop_stalled(pid : Int64) : Array(ProcessTree::Member)
      running = @@running[pid]?
      return [] of ProcessTree::Member unless running

      ProcessStopper.new(ProcessTree.of(pid, group: running.grouped), STALLED_GRACE, STALLED_GRACE).stop
    end

    def self.running? : Bool
      !@@running.empty? || @@starting > 0
    end

    # How long to keep the output pipe open after the process has exited so the
    # reading fiber can finish what is still sitting in it.
    #
    # The wait is idle-based rather than a flat budget. A command that leaves a
    # descendant holding the write end — a script that backgrounds a daemon, a
    # login shell that starts an ssh-agent — keeps the pipe open indefinitely,
    # and charging every such command a fixed five seconds would be paid by the
    # common case to serve the rare one. So the drain continues only while the
    # pump is still delivering lines: one quiet interval means nothing more is
    # coming and the reader can be taken away. `DRAIN_LIMIT` caps the total in
    # case something keeps writing forever, and hitting that cap is reported in
    # the output rather than passed off as the whole of it.
    DRAIN_IDLE  = 200.milliseconds
    DRAIN_LIMIT = 5.seconds

    # `group_launcher` is the argv prefix that starts a command in a process
    # group of its own (see `ProcessGroup`), or nil to start it directly.
    # `terminal_watch` is how often a running command is checked for having
    # stopped at the terminal, or nil never to look — the default wherever
    # Fluxion has no terminal for a command to stop at.
    def initialize(@group_launcher : Array(String)? = ProcessGroup.launcher,
                   @terminal_watch : Time::Span? = SystemShellRunner.default_terminal_watch)
      RunEnvironment.refresh
    end

    def self.default_terminal_watch : Time::Span?
      TERMINAL_WATCH if controlling_terminal?
    end

    private def self.controlling_terminal? : Bool
      File.open("/dev/tty", "r+", &.tty?)
    rescue IO::Error
      false
    end

    # Looked up after a refresh, so a tool an earlier step installed into a
    # per-user directory is found by the step that needs it.
    def resolve_command(name : String) : String?
      RunEnvironment.refresh
      Host.resolve_command(name)
    end

    def run(command : Command, &sink : String ->) : ProcessResult
      argv = Sudo.for_effect(command.argv)
      started = Time.instant
      RunEnvironment.refresh

      # Privileged commands are not given a group. On a terminal sudo runs its
      # command in a session of its own, so a group made here would hold sudo
      # and nothing else; they are stopped through the process tree alone.
      launcher = Sudo.invocation?(command.argv) ? nil : @group_launcher
      if launcher && !startable?(command, argv.first)
        return start_failure(argv.first, "not found or not executable", started)
      end

      reader, writer = IO.pipe
      @@starting += 1
      process = begin
        launch(command, launcher ? launcher + argv : argv, writer)
      rescue error : File::Error | RuntimeError
        @@starting -= 1
        writer.close
        reader.close
        return start_failure(argv.first, error.message, started)
      end
      writer.close

      output = OutputCollector.new(reader, command.sensitive, sink)
      outcome = supervise(process, argv, command.timeout, grouped: !launcher.nil?)

      # Whatever the command installed is on PATH for the next one, and for
      # any `when` guard evaluated in between.
      RunEnvironment.refresh

      # Measured before the drain below, so a command that leaves a daemon
      # holding the pipe is not reported as having taken the drain's time.
      elapsed = Time.instant - started

      result_for(outcome, output.finish, command.timeout, elapsed)
    end

    private def launch(command : Command, argv : Array(String), writer : IO::FileDescriptor) : Process
      Process.new(
        argv.first,
        argv[1..],
        env: process_env(command),
        # The parent's environment is inherited so package managers find
        # their configuration; the command's own values overlay it.
        clear_env: false,
        chdir: command.working_dir,
        input: Process::Redirect::Close,
        output: writer,
        # Merged into one stream: interleaving matters more for diagnosing a
        # failure than knowing which descriptor a line came from.
        error: writer,
      )
    end

    private def start_failure(executable : String, reason : String?, started : Time::Instant) : ProcessResult
      ProcessResult.new(127, "", "Failed to start process: #{executable}: #{reason}", Time.instant - started)
    end

    private def result_for(outcome : Outcome, output : String, timeout : Time::Span,
                           elapsed : Time::Span) : ProcessResult
      case outcome.ending
      in .exited?
        ProcessResult.new(outcome.exit_code, output, "", elapsed)
      in .timed_out?
        ProcessResult.new(TIMEOUT_EXIT_CODE, output, timeout_message(timeout, outcome.survivors), elapsed)
      in .wanted_terminal?
        ProcessResult.new(TERMINAL_EXIT_CODE, output,
          left_running(WANTED_TERMINAL, outcome.survivors), elapsed)
      end
    end

    # Conventional exit code for "killed by a timeout", matching `timeout(1)`.
    TIMEOUT_EXIT_CODE = 124

    # What a shell reports for a job stopped by SIGTTIN: 128 plus the signal.
    TERMINAL_EXIT_CODE = 128 + Signal::TTIN.value

    WANTED_TERMINAL = "The command stopped to read from the terminal, which Fluxion does not hand to the " \
                      "commands it runs — most often a password prompt (sudo, ssh, gpg). It was stopped; " \
                      "anything typed at that prompt went nowhere. If the command calls sudo, give the item " \
                      "`sudo: true` or set policy.requireSudo: true, so the password is asked for once, " \
                      "before the run starts."

    private def process_env(command : Command) : Hash(String, String)
      env = command.env.dup
      # Communicated through the environment as well as chdir, because a shell
      # started by the command reads PWD rather than asking the kernel.
      command.working_dir.try { |directory| env["PWD"] = directory }
      env
    end

    # Waits for exit while the command is on record as running. Returns its
    # exit code, or nil and whatever outlived the attempt to stop it when the
    # timeout ran out.
    #
    # A command that leads its own group is also registered with
    # `ProcessGroup` for the length of it, so a hard exit of Fluxion does not
    # leave the group running.
    private def supervise(process : Process, argv : Array(String), timeout : Time::Span,
                          grouped : Bool) : Outcome
      @@running[process.pid] = Running.new(argv, grouped)
      @@starting -= 1
      ProcessGroup.track(process.pid) if grouped
      await(process, timeout, grouped)
    ensure
      @@running.delete(process.pid)
      ProcessGroup.untrack(process.pid) if grouped
    end

    # With the launcher in front, a missing command would start successfully —
    # as the launcher — and only then fail, losing the plain "could not start"
    # answer callers rely on. So the question is asked before spawning.
    #
    # Asked the way the child will answer it: a path is relative to the
    # command's own directory, and a bare name is looked up on the command's
    # own PATH when it declares one. Asked of Fluxion's directory and PATH
    # instead, `argv: ["./install.sh"]` with `workingDir: ~/dotfiles` was
    # refused from anywhere but ~/dotfiles.
    private def startable?(command : Command, executable : String) : Bool
      if executable.includes?('/')
        path = command.working_dir.try { |directory| File.expand_path(executable, directory) } || executable
        return File.file?(path) && File::Info.executable?(path)
      end

      path = command.env["PATH"]?
      return !Host.resolve_command(executable).nil? unless path

      path.split(Process::PATH_DELIMITER).any? do |directory|
        candidate = File.join(directory.presence || ".", executable)
        candidate = File.expand_path(candidate, command.working_dir) if command.working_dir
        File.file?(candidate) && File::Info.executable?(candidate)
      end
    end

    # Waits for the command to exit, for as long as its timeout allows — and,
    # on a terminal, not for a command that can no longer get there.
    #
    # A command is started outside the terminal's foreground group, with its
    # input closed. One that opens the terminal anyway to ask for something —
    # `sudo` in a script, with no credential cached — is stopped by the
    # kernel the moment it reads, its whole group with it, and stays stopped:
    # the prompt is on the screen, nothing reads what is typed at it (so the
    # terminal echoes a password in the clear), and the run sits there until
    # the item's timeout. Seen stopped on two looks running, it is not coming
    # back by itself, and is ended with the reason instead. One process
    # stopped while the rest of its group runs is somebody's `kill -STOP`,
    # not the terminal, and is left alone (`ProcessTree#stopped_at_terminal`).
    private def await(process : Process, timeout : Time::Span, grouped : Bool) : Outcome
      result = Channel(Process::Status).new(1)
      spawn { result.send(process.wait) rescue nil }

      deadline = Time.instant + timeout
      watch = @terminal_watch
      sightings = 0

      loop do
        remaining = deadline - Time.instant
        return Outcome.new(Ending::TimedOut, survivors: SystemShellRunner.stop(process.pid)) unless remaining.positive?

        select
        when status = result.receive
          return Outcome.new(Ending::Exited, exit_code_of(status))
        when timeout(watch ? {watch, remaining}.min : remaining)
        end
        next unless watch

        sightings = ProcessTree.of(process.pid, group: grouped).stopped_at_terminal.empty? ? 0 : sightings + 1
        next if sightings < 2

        return Outcome.new(Ending::WantedTerminal, survivors: SystemShellRunner.stop_stalled(process.pid))
      end
    end

    # A command a signal killed has no exit code of its own, and asking
    # `Process::Status` for one raises. That is an ordinary way for a command
    # to end here — Ctrl-C on a terminal reaches it directly, and so does the
    # second interrupt through `stop_running` — so it is reported the way a
    # shell would: 128 plus the signal number.
    private def exit_code_of(status : Process::Status) : Int32
      status.exit_code? || 128 + (status.exit_signal?.try(&.value) || 0)
    end

    private def timeout_message(timeout : Time::Span, survivors : Array(ProcessTree::Member)) : String
      left_running("Process timed out after #{timeout}", survivors)
    end

    private def left_running(message : String, survivors : Array(ProcessTree::Member)) : String
      return message if survivors.empty?

      # Said out loud because the alternative is a later step failing on a
      # lock with nothing to connect it to this one.
      "#{message}; still running and could not be stopped: " \
      "#{Text.singular_or_plural(survivors.size, "pid")} #{survivors.map(&.pid).join(", ")}"
    end

    # What one command writes, read on its own fiber so that a process writing
    # more than a pipe buffer cannot deadlock against a parent waiting on exit.
    private class OutputCollector
      # Lines counted so far, so that `drain` can tell "still arriving" from
      # "nothing more is coming". Fibers are cooperatively scheduled and neither
      # side yields mid-increment, so a plain counter is enough; it never needs
      # to be exact, only to change when work happens.
      @delivered = 0

      # The sink is taken as a proc rather than yielded to: the pump runs on its
      # own fiber, and Crystal cannot forward a block across that boundary.
      def initialize(@reader : IO::FileDescriptor, sensitive : Array(ShellEnvironmentVariable), @sink : Proc(String, Nil))
        @capture = BoundedCapture.new
        @sanitizer = Redaction::StreamingSanitizer.new(sensitive)
        @done = Channel(Nil).new
        spawn { pump }
      end

      # Call once the process is gone: collects what is left and returns the
      # captured output.
      def finish : String
        # The pump is allowed to reach the end of the stream before the reader
        # is taken away from it. A process can exit with output still in the
        # pipe the pump has not read yet; closing the reader at that point
        # raises inside the pump and those bytes are lost, which is precisely
        # the tail of the output a failure message exists to show.
        deliver(TRUNCATED_DRAIN) unless drain

        # Unconditional: reaching the end of the stream does not close the
        # reader, so without this the read end of every command's pipe would
        # leak. Closing a second time does nothing.
        @reader.close rescue nil

        if trailing = @sanitizer.finish.presence
          deliver(trailing)
        end
        @capture.to_s
      end

      private def deliver(line : String) : Nil
        @sink.call(line)
        @capture << line
      end

      private def pump : Nil
        @reader.each_line do |raw|
          @delivered += 1
          line = raw.bytesize > MAX_LINE_BYTES ? TRUNCATED_LINE : @sanitizer.line(raw)
          next if line.empty?
          @capture << line
          @sink.call(line)
        end
      rescue IO::Error
        # Most often the reader was closed to break this fiber out of a pipe
        # that something outliving the command is still holding open. A genuine
        # read error on the pipe, or one raised by the caller's own sink, lands
        # here too; in every case whatever was read before it is still worth
        # reporting, and the exit code is what decides the step's outcome.
      ensure
        @done.send(nil)
      end

      # Waits for the pump to finish reading, for as long as it keeps making
      # progress. Returns true when the stream ended on its own.
      #
      # Returns false when the reader had to be taken away while it was still
      # delivering because `DRAIN_LIMIT` ran out — the one case that loses
      # something. A pipe merely held open and quiet for `DRAIN_IDLE` by
      # something that outlived the process is closed too, and returns true.
      private def drain : Bool
        deadline = Time.instant + DRAIN_LIMIT
        truncated = false

        loop do
          seen = @delivered

          select
          when @done.receive
            return true
          when timeout(DRAIN_IDLE)
          end

          break if @delivered == seen

          if Time.instant >= deadline
            truncated = true
            break
          end
        end

        @reader.close rescue nil
        @done.receive
        !truncated
      end
    end

    # Keeps the first and last of a stream, with a marker for what was dropped.
    private class BoundedCapture
      def initialize
        @head = String::Builder.new
        @head_bytes = 0
        @tail = Deque(String).new
        @tail_bytes = 0
        @dropped = 0
      end

      def <<(line : String) : Nil
        if @head_bytes < MAX_CAPTURE_HEAD
          @head << line << '\n'
          @head_bytes += line.bytesize + 1
          return
        end

        @tail << line
        @tail_bytes += line.bytesize + 1
        while @tail_bytes > MAX_CAPTURE_TAIL && (evicted = @tail.shift?)
          @tail_bytes -= evicted.bytesize + 1
          @dropped += 1
        end
      end

      def to_s : String
        head = @head.to_s
        return head if @tail.empty? && @dropped == 0

        String.build do |io|
          io << head
          io << "… [" << @dropped << " lines omitted] …\n" if @dropped > 0
          @tail.each { |line| io << line << '\n' }
        end
      end
    end
  end

  # A runner that records what it was asked to do and replays canned results.
  #
  # This is what lets the module executors be tested exhaustively: their real
  # contract is the argv they build and how they read a result, and both are
  # observable here without a package manager in sight.
  class FakeShellRunner < ShellRunner
    getter commands : Array(Command)

    # Output lines to emit for a matching command, keyed the same way.
    property output : Hash(String, Array(String))

    def initialize
      @commands = [] of Command
      @results = {} of String => ProcessResult
      @output = {} of String => Array(String)
      @default = ProcessResult.new(0)
      @known_commands = Set(String).new
    end

    # Queues a result for any command whose argv joins to a string containing
    # `matching`.
    def on(matching : String, result : ProcessResult) : self
      @results[matching] = result
      self
    end

    def on(matching : String, exit_code : Int32, stdout : String = "") : self
      on(matching, ProcessResult.new(exit_code, stdout))
    end

    def default(result : ProcessResult) : self
      @default = result
      self
    end

    def available(*names : String) : self
      names.each { |name| @known_commands << name }
      self
    end

    def command_exists?(name : String) : Bool
      @known_commands.includes?(name)
    end

    # A plausible location for anything `available` declared, so a caller that
    # needs the path gets an answer consistent with `command_exists?` rather
    # than falling through to the real `PATH`.
    def resolve_command(name : String) : String?
      return unless command_exists?(name)
      File.join("/usr/bin", name)
    end

    def run(command : Command, &sink : String ->) : ProcessResult
      @commands << command
      joined = command.argv.join(' ')

      @output.each do |matching, lines|
        next unless joined.includes?(matching)
        lines.each { |line| sink.call(line) }
      end

      @results.each { |matching, result| return result if joined.includes?(matching) }
      @default
    end

    # Every argv seen, joined, for concise assertions.
    def argv : Array(Array(String))
      @commands.map(&.argv)
    end

    def ran?(matching : String) : Bool
      @commands.any?(&.argv.join(' ').includes?(matching))
    end
  end
end
