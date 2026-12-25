module Fluxion::Executor
  # An AUR helper is there when its command is: whether pacman installed it
  # from a repository, makepkg built it, or the user did either by hand is the
  # same answer to "can the next step run paru".
  class AurHelperProbe < Probe
    def supports?(item : StepItem) : Bool
      item.item_type.aur_helper?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      return InstallationStatus::InstalledByProbe.new(item.key) if runner.command_exists?(item.key)

      InstallationStatus::NotInstalled.new(item.key)
    end
  end
end
