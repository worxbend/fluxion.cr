module Fluxion::Executor
  # Anything identified by an absolute path existing.
  class PathProbe < Probe
    # `CompiledBinary` is retained for the same reason the enum member is:
    # nothing produces it since `binary-downloads` was removed, but state files
    # previous runs wrote still contain it, and `status` should answer for
    # those rather than reporting "no probe registered".
    #
    # `FileWrite` is deliberately not here any more. "The path exists" called
    # an edited, chmod-ed or chown-ed file installed, so `status` and `diff`
    # could not see the drift this kind exists to correct; `FileWriteProbe`
    # compares what is declared instead.
    TYPES = [ItemType::CompiledBinary, ItemType::OhMyZsh, ItemType::GpgKey]

    def supports?(item : StepItem) : Bool
      TYPES.includes?(item.item_type) && item.key.starts_with?('/')
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      info = File.info?(item.key)
      return InstallationStatus::NotInstalled.new(item.key) unless info

      InstallationStatus::InstalledByProbe.new(item.key)
    end
  end

  # `file-writes` destinations, compared with what the profile declares:
  # content always, mode and ownership when the item names them.
  class FileWriteProbe < Probe
    def supports?(item : StepItem) : Bool
      item.item_type.file_write? && item.key.starts_with?('/')
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      file = item.step.as?(FileWriteStep).try(&.files.find { |candidate| candidate.item_key == item.key })
      # An item known only from the state file has no declaration left to
      # compare with; whether the path is still there is all that can be said.
      return presence(item) unless file

      drift = FileWriter.new(runner, escalate: privileged?).drift(FileWriter.request(file))
      return InstallationStatus::InstalledByProbe.new(item.key) if drift.none?
      InstallationStatus::NotInstalled.new(item.key, drift.to_s)
    rescue error : FileWriter::NeedsRoot
      InstallationStatus::Unknown.new(item.key, error.message || "only root can compare it", needs_root: true)
    rescue error : ExecutionError
      # A source that cannot be read, or a comparison as root that failed:
      # the question was not answered, which is not the same as "the file is
      # wrong".
      InstallationStatus::Unknown.new(item.key, error.message || "could not compare")
    end

    private def presence(item : StepItem) : InstallationStatus
      return InstallationStatus::InstalledByProbe.new(item.key) if File.info?(item.key)
      InstallationStatus::NotInstalled.new(item.key)
    end
  end
end
