module Fluxion::Executor
  # `system-update` on pacman, for the reports: whether the sync databases
  # know of an upgrade that is not installed.
  #
  # Only `status`, `diff` and `explain` ask this. `apply` must not: the
  # answer comes from the databases already on disk, so it is "nothing
  # pending" for as long as nobody refreshes them, and refreshing them is the
  # step's own job. An apply that asked first would never run it.
  #
  # The other managers have no probe. Their equivalent question needs the
  # network or root (`apt-get update`, `dnf check-update`), which a report
  # may not use.
  class PendingUpgradesProbe < Probe
    def supports?(item : StepItem) : Bool
      return false unless item.item_type.system_update?
      manager = item.package_manager
      !manager.nil? && (manager.pacman? || manager.aur?)
    end

    # `pacman -Qu` lists what would be upgraded and exits 1 when that is
    # nothing. A package the user holds back with `IgnorePkg` is listed too,
    # marked `[ignored]`, and is not something an upgrade would change.
    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      return InstallationStatus::Unknown.new(item.key, "pacman is not on PATH") unless runner.command_exists?("pacman")

      result = runner.run(Command.new(["pacman", "-Qu"], timeout: SLOW_PROBE_TIMEOUT))
      pending = result.stdout.lines.count { |line| !line.strip.empty? && !line.includes?("[ignored]") }
      return InstallationStatus::NotInstalled.new(item.key) if result.success? && pending > 0
      return InstallationStatus::InstalledByProbe.new(item.key) if result.exit_code.in?(0, 1)

      InstallationStatus::Unknown.new(item.key, "pacman -Qu exited #{result.exit_code}")
    end
  end
end
