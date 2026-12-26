module Fluxion::Executor
  # Waits out another process holding the package manager's lock, then runs
  # the command again.
  #
  # On a fresh Ubuntu install `unattended-upgrades` or a second terminal's
  # `apt-get` often holds `/var/lib/dpkg/lock-frontend` for minutes. apt does
  # not wait by default: it exits 100 with "Could not get lock", and a whole
  # package list failed item by item in the fallback, each with the same lock
  # error, although nothing was wrong with any of the packages. zypper, pacman
  # and snap refuse the same way. What such a failure means is "not yet", so
  # the command is run again after a pause that grows from `FIRST_PAUSE` to
  # `MAX_PAUSE`.
  #
  # Only commands Fluxion builds for a package manager are retried, and only
  # when their output carries that manager's own lock message: rerunning one
  # that failed for any other reason would repeat a real failure, and a
  # profile's own shell command may not be safe to run twice.
  #
  # The budget covers one episode of contention across the whole run, not one
  # command: when a batch gives up and falls back to one process per package,
  # the packages after it would otherwise each wait the full budget again. An
  # episode ends when a package manager command gets past the lock. Ctrl-C
  # ends the wait at once, and the command's last result stands.
  # Whether pacman's database lock still belongs to anyone.
  #
  # `/var/lib/pacman/db.lck` is created by whichever libalpm client starts a
  # transaction and removed when it ends. Nothing in the file says who made
  # it, so "is it stale" can only be answered by looking for a process that
  # could be its owner.
  module PacmanLock
    PATH = "/var/lib/pacman/db.lck"

    # The commands Fluxion runs that take this lock.
    CLIENTS = ["pacman", "paru", "yay"]

    # Process names that take the lock: pacman and the front ends that link
    # libalpm or drive pacman for the length of a build. Matched as prefixes
    # of `/proc/<pid>/comm`, which the kernel cuts to fifteen characters.
    OWNERS = ["pacman", "pamac", "packagekit", "paru", "yay", "makepkg", "octopi"]

    STALE_MESSAGE = "#{PATH} is a stale lock: the file exists but no pacman, pamac, PackageKit or AUR " \
                    "helper process is running, so nothing will ever release it. An interrupted " \
                    "pacman leaves it behind. Check that no package manager is open, remove it with " \
                    "`sudo rm #{PATH}`, and run again."

    # True when the lock file exists and no process that could own it does.
    #
    # The file is looked at before and after the processes: a pacman that
    # finished in between took its lock with it, and one that started in
    # between made a new file, and neither of those is a stale lock.
    def self.stale?(path : String = PATH, proc : String = "/proc") : Bool
      before = File.info?(path)
      return false unless before
      return false if owner_running?(proc)

      after = File.info?(path)
      !after.nil? && after.same_file?(before) && after.modification_time == before.modification_time
    end

    def self.owner_running?(proc : String = "/proc") : Bool
      Dir.each_child(proc) do |entry|
        next unless entry.each_char.all?(&.ascii_number?)
        name = File.read(File.join(proc, entry, "comm")).strip rescue next
        return true if OWNERS.any? { |owner| name.starts_with?(owner) }
      end
      false
    rescue File::Error
      # Without /proc there is no telling, and "nobody holds it" is the
      # answer that would stop a wait that might have been worth it.
      true
    end
  end

  class LockWaitingRunner < ShellRunner
    BUDGET      = 15.minutes
    FIRST_PAUSE = 5.seconds
    MAX_PAUSE   = 30.seconds

    # How often a pause looks at the cancellation signal.
    POLL = 250.milliseconds

    # What each manager prints when another process holds its lock, matched
    # without regard to case. Keyed by the executable's basename.
    APT_LOCKED = ["could not get lock", "unable to acquire the dpkg frontend lock",
                  "unable to lock the administration directory", "unable to lock directory"]
    LOCK_MESSAGES = {
      "apt-get" => APT_LOCKED,
      "apt"     => APT_LOCKED,
      "dpkg"    => APT_LOCKED,
      "zypper"  => ["system management is locked"],
      "pacman"  => ["unable to lock database"],
      "paru"    => ["unable to lock database"],
      "yay"     => ["unable to lock database"],
      "dnf"     => ["failed to obtain the transaction lock", "failed to obtain lock"],
      "snap"    => ["change in progress"],
    }

    # The lock messages above are matched as English text, so the commands
    # they are matched against are made to speak it. Without this a host with
    # a German or Ukrainian locale printed a translated "unable to lock
    # database", the wait never started, and a lock held for a few seconds
    # failed the whole batch and then every package after it. `LC_ALL`
    # outranks `LANG`, `LANGUAGE` and every `LC_*`, and sudo passes it on.
    PARSED_OUTPUT_ENV = {"LC_ALL" => "C"}

    # An AUR helper is not only a package manager: it runs `makepkg`, and so
    # every build and test suite of every package. Under `LC_ALL=C` those run
    # with an ASCII character set, and a build that reads a UTF-8 file with
    # the locale's encoding — Python's `open()`, a Ruby gemspec, a test that
    # prints a non-ASCII name — fails under Fluxion and passes from a shell.
    # `C.UTF-8` keeps the messages English and the character set UTF-8; glibc
    # has it built in on every Arch system. `LANGUAGE` is cleared by name
    # because, unlike plain `C`, it is not ignored under `C.UTF-8`.
    BUILDING_OUTPUT_ENV = {"LC_ALL" => "C.UTF-8", "LANGUAGE" => "C"}
    BUILDERS            = ["paru", "yay"]

    getter waited : Time::Span = Time::Span.zero

    # `pause` replaces the real sleep, and `stale_lock` the look at the host's
    # pacman lock, for specs.
    def initialize(@inner : ShellRunner,
                   @cancellation : CancellationSignal = CancellationSignal.never,
                   @budget : Time::Span = BUDGET,
                   @pause : (Time::Span -> Nil)? = nil,
                   @stale_lock : Proc(Bool) = -> { PacmanLock.stale? })
    end

    # The lock messages of the package manager `argv` runs, or nil when it
    # runs something else. Looks past a `sudo` marker, normalised or not.
    def self.lock_messages(argv : Array(String)) : Array(String)?
      target(argv).try { |name| LOCK_MESSAGES[name]? }
    end

    # The basename of the executable `argv` runs, past a `sudo` marker.
    def self.target(argv : Array(String)) : String?
      rest = Sudo.invocation?(argv) ? argv[1..] : argv
      rest.skip_while { |word| word == "-n" || word == "--" }.first?.try { |path| File.basename(path) }
    end

    def run(command : Command, &sink : String ->) : ProcessResult
      messages = LockWaitingRunner.lock_messages(command.argv)
      return @inner.run(command) { |line| sink.call(line) } unless messages

      builds = BUILDERS.includes?(LockWaitingRunner.target(command.argv))
      command = command.with_env(builds ? BUILDING_OUTPUT_ENV : PARSED_OUTPUT_ENV)
      result = @inner.run(command) { |line| sink.call(line) }

      pause = FIRST_PAUSE
      while locked?(command, result, messages)
        if stale_pacman_lock?(command)
          sink.call(PacmanLock::STALE_MESSAGE)
          return ProcessResult.new(result.exit_code, result.stdout, PacmanLock::STALE_MESSAGE, result.elapsed)
        end

        remaining = @budget - @waited
        if remaining <= Time::Span.zero || @cancellation.cancelled?
          sink.call("#{target(command)} is still locked by another process; giving up after waiting #{describe(@waited)}")
          return result
        end

        pause = {pause, remaining}.min
        sink.call("#{target(command)} is locked by another process; trying again in #{describe(pause)}")
        wait(pause)
        @waited += pause
        return result if @cancellation.cancelled?

        pause = {pause * 2, MAX_PAUSE}.min
        result = @inner.run(command) { |line| sink.call(line) }
      end

      # Past the lock, whatever the outcome: the next contention is a new
      # episode with the whole budget again.
      @waited = Time::Span.zero
      result
    end

    def command_exists?(name : String) : Bool
      @inner.command_exists?(name)
    end

    def resolve_command(name : String) : String?
      @inner.resolve_command(name)
    end

    private def locked?(command : Command, result : ProcessResult, messages : Array(String)) : Bool
      return false if command.success?(result.exit_code)
      output = "#{result.stdout}\n#{result.stderr}".downcase
      messages.any? { |message| output.includes?(message) }
    end

    # pacman's lock is a file, not a held lock: whoever creates it owns the
    # database until they delete it, and a pacman that was killed never does.
    # Waiting for that is waiting for nothing.
    private def stale_pacman_lock?(command : Command) : Bool
      PacmanLock::CLIENTS.includes?(target(command)) && @stale_lock.call
    end

    private def wait(span : Time::Span) : Nil
      if pause = @pause
        return pause.call(span)
      end

      deadline = Time.instant + span
      until @cancellation.cancelled?
        left = deadline - Time.instant
        break if left <= Time::Span.zero
        sleep({left, POLL}.min)
      end
    end

    private def target(command : Command) : String
      LockWaitingRunner.target(command.argv) || "the package manager"
    end

    private def describe(span : Time::Span) : String
      seconds = span.total_seconds.round.to_i
      seconds < 60 ? "#{seconds}s" : "#{seconds // 60}m#{(seconds % 60).to_s.rjust(2, '0')}s"
    end
  end
end
