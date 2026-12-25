module Fluxion::Executor
  # Whether a package declared `state: absent` is in fact absent.
  #
  # The question is the installed-probe's, asked through that probe so the
  # two can never disagree about a package, with the answer turned round:
  # "installed" for an item means its declared state holds, and here the
  # declared state is that the package is not there.
  class PackageRemovalProbe < Probe
    # How a satisfied removal reads wherever a status is printed.
    ABSENT = "already absent"

    def initialize(@packages : Probe = PackageProbe.new, @flatpaks : Probe = FlatpakProbe.new)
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

    private def presence(item : StepItem, runner : ShellRunner) : InstallationStatus
      flatpak = item.package_manager.try(&.flatpak?)
      installed = StepItem.new(item.step_name, item.key,
        flatpak ? ItemType::Flatpak : ItemType::Package, item.display_name, item.package_manager)
      (flatpak ? @flatpaks : @packages).probe(installed, runner)
    end
  end
end
