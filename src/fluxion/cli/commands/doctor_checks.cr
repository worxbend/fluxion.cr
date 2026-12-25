require "socket"

module Fluxion::CLI
  # One line of `doctor`'s answer.
  #
  # `hint` is what to do about it. A check that only says what is wrong sends
  # the reader to a search engine; the fix is usually one command, and
  # `doctor` knows which.
  record DoctorCheck,
    level : Level,
    name : String,
    detail : String,
    hint : String? = nil do
    enum Level
      Pass
      Warn
      Fail

      def label : String
        to_s.downcase
      end
    end

    def self.pass(name : String, detail : String) : self
      new(Level::Pass, name, detail)
    end

    def self.warn(name : String, detail : String, hint : String? = nil) : self
      new(Level::Warn, name, detail, hint)
    end

    def self.fail(name : String, detail : String, hint : String? = nil) : self
      new(Level::Fail, name, detail, hint)
    end
  end

  # The checks that are about pacman's own state rather than the profile.
  #
  # Each is something that makes every package step of a run fail in the same
  # confusing way — a stale lock, a keyring too old to verify today's
  # packages, a sync database naming versions the mirrors have dropped — and
  # that takes one command to fix once somebody says what it is.
  #
  # `root` and `now` are parameters so a spec can lay out a filesystem and a
  # date; nothing here runs a command.
  class PacmanReadiness
    # Processes that legitimately hold the database lock.
    LOCK_HOLDERS = %w[pacman paru yay pamac makepkg packagekitd]

    # Arch rotates packager keys a few times a year; past this a fresh
    # mirror's packages start failing signature checks.
    KEYRING_STALE = 120.days

    # Mirrors keep a package version for days, not weeks.
    DATABASE_STALE = 14.days

    def initialize(@root : String = "/", @now : Time = Time.utc)
    end

    def checks : Array(DoctorCheck)
      [lock, keyring, keyring_age, databases].compact
    end

    def lock : DoctorCheck
      path = at("var/lib/pacman/db.lck")
      return DoctorCheck.pass("pacman lock", "not held") unless File.exists?(path)

      if holder = lock_holder
        return DoctorCheck.warn("pacman lock", "held by #{holder}",
          "Another package operation is running. apply waits for it; let it finish first.")
      end

      DoctorCheck.fail("pacman lock", "#{path} exists but no package manager is running",
        "A pacman run was interrupted and left its lock behind. Remove it: sudo rm #{path}")
    end

    def keyring : DoctorCheck?
      directory = at("etc/pacman.d/gnupg")
      return DoctorCheck.pass("pacman keyring", "initialised") if File.exists?(File.join(directory, "pubring.gpg"))

      DoctorCheck.fail("pacman keyring", "#{directory} is not initialised",
        "No package signature can be verified. Run: sudo pacman-key --init && sudo pacman-key --populate")
    end

    # How long ago the keyring packages were last installed. A package's
    # `desc` is written when it is installed or upgraded.
    def keyring_age : DoctorCheck?
      stale = keyring_packages.compact_map do |name, installed|
        age = @now - installed
        "#{name} (#{age.total_days.to_i} days)" if age > KEYRING_STALE
      end
      return if keyring_packages.empty?
      return DoctorCheck.pass("keyring packages", "up to date") if stale.empty?

      DoctorCheck.warn("keyring packages", "not updated for a long time: #{stale.join(", ")}",
        "Packages signed with newer keys will fail to verify. Run a full upgrade (sudo pacman -Syu); " \
        "if that itself fails on signatures, upgrade the keyring package first.")
    end

    def databases : DoctorCheck
      files = Dir.glob(File.join(at("var/lib/pacman/sync"), "*.db"))
      if files.empty?
        return DoctorCheck.warn("package databases", "none downloaded yet",
          "pacman cannot find any package until they are. Run: sudo pacman -Syu")
      end

      age = @now - files.min_of { |file| File.info(file).modification_time }
      return DoctorCheck.pass("package databases", "refreshed #{describe(age)} ago") if age <= DATABASE_STALE

      DoctorCheck.warn("package databases", "last refreshed #{describe(age)} ago",
        "Mirrors have moved on, so installs can fail with 404. Run a full upgrade first: sudo pacman -Syu")
    end

    private def keyring_packages : Array({String, Time})
      Dir.glob(File.join(at("var/lib/pacman/local"), "*-keyring-*", "desc")).compact_map do |desc|
        directory = File.basename(File.dirname(desc))
        # `archlinux-keyring-20260101-1` is the package `archlinux-keyring`.
        name = directory.sub(/-[^-]+-[^-]+\z/, "")
        {name, File.info(desc).modification_time}
      end
    end

    # The name and pid of a running process that may hold the lock, or nil.
    private def lock_holder : String?
      Dir.glob(File.join(at("proc"), "[0-9]*", "comm")).each do |comm|
        name = File.read(comm).strip rescue next
        return "#{name} (pid #{File.basename(File.dirname(comm))})" if LOCK_HOLDERS.includes?(name)
      end
      nil
    end

    private def describe(age : Time::Span) : String
      days = age.total_days.to_i
      days.zero? ? "#{age.total_hours.to_i} hours" : Text.pluralize(days, "day")
    end

    private def at(relative : String) : String
      File.join(@root, relative)
    end
  end

  # Checks that are true of any host: room on disk, a route to a mirror.
  class HostReadiness
    # Below this a desktop profile's downloads and unpacked packages do not
    # fit; below the second, pacman itself starts failing mid-transaction.
    DISK_WARN_KIB = 5_i64 * 1024 * 1024
    DISK_FAIL_KIB = 1_i64 * 1024 * 1024

    CONNECT_TIMEOUT = 4.seconds

    # Reachability is asked of the first mirror pacman would use, because that
    # is the host a run is about to depend on.
    MIRRORLIST        = "etc/pacman.d/mirrorlist"
    FALLBACK_ENDPOINT = "archlinux.org"

    def initialize(@runner : Executor::ShellRunner,
                   @reachable : (String -> Bool) = ->HostReadiness.connects?(String))
    end

    # Free space where packages land and where the user's files do.
    def disk(paths : Array(String)) : Array(DoctorCheck)
      result = @runner.run(Executor::Command.new(["df", "-Pk"] + paths, timeout: 10.seconds))
      return [] of DoctorCheck unless result.success?

      seen = Set(String).new
      result.stdout.lines.skip(1).compact_map do |line|
        fields = line.split
        available = fields[3]?.try(&.to_i64?)
        mount = fields[5]?
        next unless available && mount && seen.add?(mount)
        disk_check(mount, available)
      end
    end

    def network(mirrorlist : String = File.join("/", MIRRORLIST)) : DoctorCheck
      host = HostReadiness.mirror_host(mirrorlist) || FALLBACK_ENDPOINT
      return DoctorCheck.pass("network", "#{host} is reachable") if @reachable.call(host)

      DoctorCheck.warn("network", "cannot reach #{host} on port 443",
        "Package installs and downloads will fail until the network is up.")
    end

    # The host of the first uncommented `Server =` line.
    def self.mirror_host(mirrorlist : String) : String?
      return unless File.file?(mirrorlist)
      File.each_line(mirrorlist) do |line|
        match = line.match(/\A\s*Server\s*=\s*https?:\/\/([^\/:\s]+)/)
        return match[1] if match
      end
      nil
    rescue File::Error
      nil
    end

    def self.connects?(host : String) : Bool
      TCPSocket.new(host, 443, dns_timeout: CONNECT_TIMEOUT, connect_timeout: CONNECT_TIMEOUT).close
      true
    rescue Socket::Error | IO::Error
      false
    end

    private def disk_check(mount : String, available_kib : Int64) : DoctorCheck
      free = "%.1f GiB free" % (available_kib / (1024.0 * 1024.0))
      name = "disk space #{mount}"
      if available_kib < DISK_FAIL_KIB
        return DoctorCheck.fail(name, free, "Package installs will fail part-way. Free some space first.")
      end
      if available_kib < DISK_WARN_KIB
        return DoctorCheck.warn(name, free, "A large profile may not fit. Consider freeing space first.")
      end
      DoctorCheck.pass(name, free)
    end
  end
end
