module Fluxion::Executor
  # Whether a package declared `state: absent` is in fact absent.
  #
  # "Installed" for an item means its declared state holds, and here the
  # declared state is that the package is not there.
  #
  # For pacman the question is not the installed-probe's turned round. That
  # probe asks `pacman -Q NAME`, which also answers for a name another package
  # *provides* and counts a group as installed only when every member is —
  # both right for "is what I need here", both wrong for "is there something
  # to remove": `pacman -R pulseaudio` knows no such target on a machine where
  # pipewire-pulse provides it, and the item then failed on every apply; and
  # a group with some members left was reported absent while they stayed.
  # So this asks about the literal name, and about any installed member of a
  # group of that name — exactly what `pacman -R NAME` would take.
  class PackageRemovalProbe < Probe
    # How a satisfied removal reads wherever a status is printed.
    ABSENT = "already absent"

    def initialize(@flatpaks : Probe = FlatpakProbe.new)
    end

    def supports?(item : StepItem) : Bool
      item.item_type.package_removal? && !item.package_manager.nil?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      case status = presence(item, runner)
      when InstallationStatus::NotInstalled then InstallationStatus::InstalledByProbe.new(item.key, description: ABSENT)
      when .installed?                      then InstallationStatus::NotInstalled.new(item.key)
      else                                       status
      end
    end

    # The step travels with the item so the Flatpak listing is the one of the
    # installation the removal names.
    private def presence(item : StepItem, runner : ShellRunner) : InstallationStatus
      return pacman_presence(item.key, runner) unless item.package_manager.try(&.flatpak?)

      installed = StepItem.new(item.step_name, item.key, ItemType::Flatpak, item.display_name,
        item.package_manager, item.step)
      @flatpaks.probe(installed, runner)
    end

    private def pacman_presence(key : String, runner : ShellRunner) : InstallationStatus
      return InstallationStatus::Unknown.new(key, "pacman is not on PATH") unless runner.command_exists?("pacman")

      name = PackageManager.pacman_local_name(key)
      result = runner.run(Command.new(["pacman", "-Qq", name], timeout: PROBE_TIMEOUT))
      unless result.success? || result.exit_code == 1
        return InstallationStatus::Unknown.new(key, "pacman exited #{result.exit_code}")
      end
      # A provider answers with its own name, which is not the one asked for.
      return InstallationStatus::InstalledByProbe.new(key) if result.success? && names(result).includes?(name)

      members = runner.run(Command.new(["pacman", "-Qgq", name], timeout: PROBE_TIMEOUT))
      present = members.success? && !names(members).empty?
      present ? InstallationStatus::InstalledByProbe.new(key) : InstallationStatus::NotInstalled.new(key)
    end

    # pacman complains about an unknown name on the same stream, so only
    # lines that can be a package name count.
    private def names(result : ProcessResult) : Array(String)
      result.stdout.lines.map(&.strip).reject { |line| line.empty? || line.includes?(' ') }
    end
  end
end
