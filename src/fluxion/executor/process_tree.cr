module Fluxion::Executor
  # A process and everything it started, as it stood at one moment.
  #
  # Stopping a command means stopping what it started too: a `bash -lc` that
  # is killed leaves its `make` running, and `sudo` that is killed leaves the
  # `pacman` it was waiting on holding the database lock. A process group
  # would be the textbook answer, and alone it does not survive contact with
  # sudo: on a terminal sudo runs its command in a new session on a pty of
  # its own, so the command is in no group Fluxion could have created. So the
  # tree is read from /proc, before the first signal is sent: once a parent
  # dies its children are re-parented and no longer findable that way.
  #
  # An unprivileged command does lead a group (`ProcessGroup` — a group, not
  # a session, so it keeps the terminal sudo's credential cache is keyed by),
  # and for one of those the group's members are read here as well.
  class ProcessTree
    PROC = "/proc"

    # `start_time` (clock ticks since boot) tells a member from a later,
    # unrelated process that was handed the same pid.
    record Member, pid : Int64, start_time : UInt64

    private record Stat, state : Char, parent : Int64, group : Int64, start_time : UInt64

    getter members : Array(Member)

    # `group` is the process group the root leads, when it leads one.
    def initialize(@members : Array(Member), @group : Int64? = nil)
    end

    # The process `root` and its descendants, parents before children.
    #
    # With `group`, also every process in the group `root` leads. An
    # unprivileged command is started as the leader of its own group
    # (`ProcessGroup`), and the group is what still holds a grandchild whose
    # parent has exited: re-parented, it is no longer a descendant of
    # anything here, and a `bash -c 'make &'` that returned would otherwise
    # leave its `make` behind.
    def self.of(root : Int64, group : Bool = false) : ProcessTree
      tree = new([] of Member, group ? root : nil)
      tree.take_in([root])
      tree
    end

    # Members that are still running. A zombie has stopped doing anything and
    # only waits for its parent to collect it, so it counts as gone.
    def survivors : Array(Member)
      @members.select { |member| alive?(member) }
    end

    def gone? : Bool
      @members.none? { |member| alive?(member) }
    end

    # Sends `signal` to every survivor, and returns the ones the kernel would
    # not let this user signal: processes that became root's, which only root
    # can stop.
    def signal(signal : Signal) : Array(Member)
      survivors.reject { |member| deliver(member, signal) }
    end

    # Members a job-control signal has stopped. For a command Fluxion started
    # that means it asked for the terminal — to read a password, usually —
    # from a process group that does not own it, and the kernel stopped the
    # group instead: SIGTTIN, or SIGTTOU when it went to change the terminal's
    # settings first.
    def stopped : Array(Member)
      @members.select { |member| current(member).try(&.state) == 'T' }
    end

    # Members the kernel stopped for reaching for the terminal, as far as
    # that can be told from outside.
    #
    # SIGTTIN and SIGTTOU are sent to the whole process group of the process
    # that read or reconfigured the terminal, so afterwards the group is
    # stopped together. A member that is stopped while another process of
    # its group carries on was stopped by somebody, on purpose — `kill
    # -STOP` on a build to give the machine a rest, a debugger — and will be
    # continued by them; ending it for "asking for a password" would throw
    # the build away. A process that ignores or blocks those signals is not
    # stopped by them, so one of those still running says nothing.
    #
    # What this cannot tell apart is a group stopped as a whole on purpose,
    # or a lone process: those still count as stopped at the terminal.
    def stopped_at_terminal : Array(Member)
      halted = stopped
      return halted if halted.empty?

      stats = ProcessTree.read_all
      halted.select do |member|
        group = stats[member.pid]?.try(&.group)
        next true unless group

        stats.none? do |pid, stat|
          stat.group == group && pid != member.pid && !stat.state.in?('T', 't', 'Z', 'X') &&
            !ProcessTree.deaf_to_terminal_stops?(pid)
        end
      end
    end

    # Lets stopped members run again. A stopped process acts on no signal but
    # SIGKILL until it does, so an interrupt sent to one waits for this.
    def wake : Nil
      stopped.each { |member| deliver(member, Signal::CONT) }
    end

    # Takes in whatever the members have started since, so a process forked
    # after the first signal does not slip past the next one.
    def refresh : Nil
      take_in(survivors.map(&.pid))
    end

    # Adds `roots`, everything descended from them and, for a tree that has
    # one, everything in its group. From one reading of the process table, so
    # the parent links are consistent with each other.
    protected def take_in(roots : Array(Int64)) : Nil
      stats = ProcessTree.read_all
      known = @members.map(&.pid).to_set
      queue = roots.dup
      @group.try { |group| stats.each { |pid, stat| queue << pid if stat.group == group } }

      visited = Set(Int64).new
      until queue.empty?
        pid = queue.shift
        next unless visited.add?(pid)
        stat = stats[pid]?
        next unless stat
        @members << Member.new(pid, stat.start_time) if known.add?(pid)
        stats.each { |child, other| queue << child if other.parent == pid }
      end
    end

    private def deliver(member : Member, signal : Signal) : Bool
      Process.signal(signal, member.pid)
      true
    rescue RuntimeError
      # Either it exited in the meantime, which is the outcome wanted, or it
      # is not ours to signal.
      !alive?(member)
    end

    private def alive?(member : Member) : Bool
      stat = current(member)
      !stat.nil? && stat.state != 'Z'
    end

    # The member's entry in the process table now, unless the pid has since
    # been handed to something else.
    private def current(member : Member) : Stat?
      stat = ProcessTree.read(member.pid)
      stat if stat && stat.start_time == member.start_time
    end

    # SIGTTIN and SIGTTOU, as bits of the masks in `/proc/<pid>/status`.
    TERMINAL_STOPS = (1_u64 << (Signal::TTIN.value - 1)) | (1_u64 << (Signal::TTOU.value - 1))

    # Whether the process ignores or blocks a terminal stop signal. Unknown
    # counts as yes: the caller then keeps to what it did before it could
    # ask, which is to take a stopped command for one that wants the terminal.
    protected def self.deaf_to_terminal_stops?(pid : Int64) : Bool
      masks = File.read(File.join(PROC, pid.to_s, "status")).each_line.compact_map do |line|
        line.split(':', 2).last.strip.to_u64?(16) if line.starts_with?("SigIgn:") || line.starts_with?("SigBlk:")
      end.to_a
      masks.size < 2 || masks.any? { |mask| mask & TERMINAL_STOPS != 0 }
    rescue IO::Error | File::Error
      true
    end

    protected def self.read_all : Hash(Int64, Stat)
      stats = {} of Int64 => Stat
      Dir.each_child(PROC) do |entry|
        pid = entry.to_i64?
        next unless pid
        read(pid).try { |stat| stats[pid] = stat }
      end
      stats
    rescue File::Error
      {} of Int64 => Stat
    end

    # `/proc/<pid>/stat` is "pid (comm) state ppid ...", and comm may itself
    # hold spaces and parentheses, so the fields are counted from the last ')'.
    protected def self.read(pid : Int64) : Stat?
      line = File.read(File.join(PROC, pid.to_s, "stat"))
      fields = line[(line.rindex(')') || return) + 1..].split
      return if fields.size < 20

      Stat.new(fields[0][0], fields[1].to_i64, fields[2].to_i64, fields[19].to_u64)
    rescue IO::Error | ArgumentError
      # The process went away between the directory listing and the read — or
      # between the open and the read, which the kernel reports from `read`
      # itself (ESRCH) and Crystal raises as a plain `IO::Error`, not the
      # `File::Error` a missing path is. Unrescued, that turned a command
      # being stopped at its timeout into a crash of the run.
      nil
    end
  end
end
