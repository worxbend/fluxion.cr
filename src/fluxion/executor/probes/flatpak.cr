module Fluxion::Executor
  # What the flatpak probes share: the installation an item belongs to.
  #
  # Flatpak's two installations are separate worlds, and an unscoped
  # `flatpak list` or `flatpak remotes` merges them. An application installed
  # for the user then satisfied a step that declares it system-wide, and the
  # system copy was never installed. Each probe asks only the installation its
  # step names.
  module FlatpakProbing
    private def scope_flags(item : StepItem) : Array(String)
      case step = item.step
      when FlatpakStep        then [step.scope.flag]
      when FlatpakRemoteStep  then [step.scope.flag]
      when PackageRemovalStep then [step.scope.flag]
      else
        # An item without its step — one read back from a state file — has no
        # scope to ask for; either installation answers for it, as before.
        [] of String
      end
    end

    private def unavailable(item : StepItem) : InstallationStatus
      InstallationStatus::Unknown.new(item.key, "flatpak is not on PATH")
    end

    private def status(item : StepItem, present : Bool) : InstallationStatus
      present ? InstallationStatus::InstalledByProbe.new(item.key) : InstallationStatus::NotInstalled.new(item.key)
    end
  end

  # Flatpak applications, and the extensions a flatpak step installs the same way.
  #
  # `flatpak install REMOTE ID` installs whatever ref ID names, and an OBS
  # plugin (com.obsproject.Studio.Plugin.*) or a GL driver is a runtime ref, not
  # an app. `flatpak list --app` leaves runtimes out, so those items read as
  # absent after every install and ran again on every run. The listing is every
  # installed ref, with the architecture and branch a profile may have pinned
  # (`FlatpakRef`).
  class FlatpakProbe < Probe
    include FlatpakProbing

    COLUMNS = "--columns=application,arch,branch"

    def supports?(item : StepItem) : Bool
      item.item_type.flatpak?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      return unavailable(item) unless runner.command_exists?("flatpak")

      argv = ["flatpak", "list"] + scope_flags(item) + [COLUMNS]
      result = runner.run(Command.new(argv, timeout: SLOW_PROBE_TIMEOUT))
      unless result.success?
        return InstallationStatus::Unknown.new(item.key, "flatpak list exited #{result.exit_code}")
      end

      wanted = FlatpakRef.parse(item.key)
      status(item, result.stdout.lines.any? { |line| listed?(wanted, line) })
    end

    # Columns are split on any whitespace: flatpak separates them with a tab,
    # and the runner turns control characters in captured output into spaces.
    private def listed?(wanted : FlatpakRef, line : String) : Bool
      columns = line.split
      id = columns[0]?
      !id.nil? && wanted.matches?(id, columns[1]?, columns[2]?)
    end
  end

  # Flatpak remotes.
  class FlatpakRemoteProbe < Probe
    include FlatpakProbing

    def supports?(item : StepItem) : Bool
      item.item_type.flatpak_remote?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      return unavailable(item) unless runner.command_exists?("flatpak")

      argv = ["flatpak", "remotes"] + scope_flags(item) + ["--columns=name"]
      result = runner.run(Command.new(argv, timeout: SLOW_PROBE_TIMEOUT))
      unless result.success?
        return InstallationStatus::Unknown.new(item.key, "flatpak remotes exited #{result.exit_code}")
      end

      status(item, result.stdout.lines.any? { |line| line.strip == item.key })
    end
  end
end
