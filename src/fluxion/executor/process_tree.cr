module Fluxion::Executor
  # A process and everything it started, as it stood at one moment.
  #
  # Stopping a command means stopping what it started too: a `bash -lc` that
  # is killed leaves its `make` running, and `sudo` that is killed leaves the
  # `pacman` it was waiting on holding the database lock. A process group
  # would be the textbook answer, and it does not survive contact with sudo:
  # on a terminal sudo runs its command in a new session on a pty of its own,
  # so the command is in no group Fluxion could have created; and moving a
  # command into a session or a background group of its own costs it the
  # terminal that sudo's per-terminal credential cache is keyed by, which is
  # what lets an AUR helper's own `sudo` find the session Fluxion keeps alive.
  # So the tree is read from /proc instead, before the first signal is sent:
  # once a parent dies its children are re-parented and no longer findable.
  class ProcessTree
    PROC = "/proc"

    # `start_time` (clock ticks since boot) tells a member from a later,
    # unrelated process that was handed the same pid.
    record Member, pid : Int64, start_time : UInt64

    private record Stat, state : Char, parent : Int64, start_time : UInt64

    getter members : Array(Member)

    def initialize(@members : Array(Member))
    end

    # The process `root` and its descendants, parents before children.
    def self.of(root : Int64) : ProcessTree
      stats = read_all
      members = [] of Member
      queue = [root]

      until queue.empty?
        pid = queue.shift
        stat = stats[pid]?
        next unless stat
        members << Member.new(pid, stat.start_time)
        stats.each { |child, other| queue << child if other.parent == pid }
      end

      new(members)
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

    # Takes in whatever the members have started since, so a process forked
    # after the first signal does not slip past the next one.
    def refresh : Nil
      known = @members.map(&.pid).to_set
      survivors.each do |member|
        ProcessTree.of(member.pid).members.each do |found|
          @members << found if known.add?(found.pid)
        end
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
      stat = ProcessTree.read(member.pid)
      !stat.nil? && stat.start_time == member.start_time && stat.state != 'Z'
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

      Stat.new(fields[0][0], fields[1].to_i64, fields[19].to_u64)
    rescue File::Error | ArgumentError
      # The process went away between the directory listing and the read.
      nil
    end
  end
end
