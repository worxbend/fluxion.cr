module Fluxion::Executor
  # Refresh and upgrade on an Arch-family system: the one spelling of it,
  # for every place that has to do it — `system-update`, a `syu` action, the
  # sync after a repository is added, and the retry of an install whose
  # databases turned out to be stale.
  #
  # Keyrings first, then everything else. On a system that has not been
  # upgraded for a while, the new packages are signed with keys the installed
  # keyring does not hold yet, and a plain `pacman -Syu` stops at "signature
  # is unknown trust" before it gets to the keyring package that would have
  # fixed it. Upgrading the keyring alone first is the documented way round,
  # and the one case where `-Sy` without `-u` is right: the upgrade follows
  # in the very next command. A machine whose databases are stale enough to
  # need the retry is exactly the machine whose keyring is old, so every site
  # gets the same sequence, not only `system-update`.
  module PacmanUpgrade
    # The packages that carry the keys an Arch-family distribution signs its
    # packages with.
    KEYRINGS = %w[
      archlinux-keyring cachyos-keyring chaotic-keyring endeavouros-keyring
      manjaro-keyring garuda-keyring artix-keyring archlinuxarm-keyring
    ]

    # Stands in for the host's keyring packages in a preview, which must not
    # ask the host anything.
    KEYRING_PLACEHOLDER = "<installed keyring packages>"

    QUERY_TIMEOUT = 30.seconds

    # The commands that refresh the databases and upgrade the system.
    # `extra` is appended to the upgrade itself: `--needed PKG...` makes it
    # install those packages in the same transaction.
    def self.commands(keyrings : Array(String), timeout : Time::Span,
                      extra : Array(String) = [] of String) : Array(Command)
      return [Command.new(PackageActionTable::PACMAN_SYU + extra, timeout: timeout)] if keyrings.empty?

      [
        Command.new(["sudo", "pacman", "-Sy", "--needed", "--noconfirm"] + keyrings, timeout: timeout),
        Command.new(["sudo", "pacman", "-Su", "--noconfirm"] + extra, timeout: timeout),
      ]
    end

    # What a dry run prints: the same sequence, without asking the host which
    # keyrings it has.
    def self.preview(timeout : Time::Span, extra : Array(String) = [] of String) : Array(Command)
      commands([KEYRING_PLACEHOLDER], timeout, extra)
    end

    def self.for_host(runner : ShellRunner, timeout : Time::Span,
                      extra : Array(String) = [] of String) : Array(Command)
      commands(installed_keyrings(runner), timeout, extra)
    end

    # The keyring packages this host has installed *from a repository it still
    # has* (`-n`): one installed by hand from a file, or left behind by a
    # repository since removed, is no target `pacman -S` can find, and naming
    # it would fail the whole upgrade.
    #
    # `pacman -Qq` prints the names it knows and complains about the rest on
    # the same stream, so only lines that are one of the names asked for count.
    def self.installed_keyrings(runner : ShellRunner) : Array(String)
      result = runner.run(Command.new(["pacman", "-Qqn"] + KEYRINGS, timeout: QUERY_TIMEOUT))
      result.stdout.lines.map(&.strip).select { |line| KEYRINGS.includes?(line) }
    end
  end

  # One run's memory of a system upgrade that failed.
  #
  # `pacman -Syu` is two things, and the first can succeed without the
  # second: the databases are refreshed, then the upgrade fails — a file
  # conflict, a package conflict `--noconfirm` answers no to, a signature, a
  # full disk. The system is then older than its databases, and any
  # `pacman -S PKG` after that installs a package built against libraries the
  # system does not have yet: the partial upgrade Arch does not support, and
  # the classic "error while loading shared libraries" on a distribution that
  # moves as fast as CachyOS.
  #
  # So a failed upgrade is remembered, and while it stands no pacman or AUR
  # package is installed for the rest of the run. Whether it stands is asked
  # of pacman, not assumed: an upgrade that failed before the databases moved
  # (no network) leaves nothing pending, and one that a later step got
  # through clears it.
  class PacmanUpgrades
    REFUSAL = "not installed: a system upgrade failed earlier in this run, after pacman's databases were " \
              "refreshed; not installing against databases newer than the system (a partial upgrade). " \
              "Get `sudo pacman -Syu` through, then apply again."

    PENDING_TIMEOUT = 30.seconds

    @standing = false
    @detail : String? = nil

    # Runs the refresh-and-upgrade sequence and returns the command that
    # decided the outcome with its result: the first to fail, or the last.
    def run(runner : ShellRunner, timeout : Time::Span, extra : Array(String) = [] of String,
            &sink : String ->) : {Command, ProcessResult}
      sequence = PacmanUpgrade.for_host(runner, timeout, extra)
      command = sequence.first
      result = ProcessResult.new(0)
      sequence.each do |step|
        command = step
        result = runner.run(step) { |line| sink.call(line) }
        break unless step.success?(result.exit_code)
      end
      failed(runner) unless command.success?(result.exit_code)
      {command, result}
    end

    # Told that a refresh-and-upgrade did not go through. `detail` is what it
    # said, for the caller whose failure is not itself shown to the user.
    def failed(runner : ShellRunner, detail : String? = nil) : Nil
      @standing = pending?(runner)
      @detail = detail if @standing
    end

    # Whether an upgrade is known to have failed. Not asked of the host:
    # `#refusal` is the question to ask before installing.
    def standing? : Bool
      @standing
    end

    # Why nothing may be installed, or nil when installing is fine.
    def refusal(runner : ShellRunner) : String?
      return unless @standing
      unless pending?(runner)
        @standing = false
        return
      end

      # Said once: every package after the first would only repeat it.
      detail, @detail = @detail, nil
      detail ? "#{REFUSAL}\nThe upgrade said:\n#{detail}" : REFUSAL
    end

    # `pacman -Qu` lists what the databases have newer than the system and
    # exits 1 when that is nothing. A package the user holds back with
    # IgnorePkg is listed too, marked, and is not an upgrade that failed.
    # An answer that cannot be read counts as pending: this is asked only
    # after an upgrade has already failed.
    private def pending?(runner : ShellRunner) : Bool
      result = runner.run(Command.new(["pacman", "-Qu"], timeout: PENDING_TIMEOUT))
      return false if result.exit_code == 1
      return true unless result.success?

      result.stdout.lines.any? { |line| line.includes?(" -> ") && !line.includes?("[ignored]") }
    end
  end
end
