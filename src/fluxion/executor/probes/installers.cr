module Fluxion::Executor
  # `toolchain` steps, answered by the file the installer leaves behind.
  #
  # Every kind but `GENERIC` knows its own (`~/.cargo/bin/rustup`,
  # `~/.sdkman/bin/sdkman-init.sh`, ...), and a `GENERIC` one says so with
  # `creates:`. Without this a toolchain step was unknown to `status` and was
  # run again on every apply: rustup-init reinstalled, nvm re-cloned.
  #
  # A step with neither a marker nor a `probeCommand` is left unclaimed, so it
  # reports as having no probe rather than as missing.
  class ToolchainProbe < Probe
    def supports?(item : StepItem) : Bool
      item.item_type.toolchain? && !configured_check?(item) && !marker(item).nil?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      path = marker(item).not_nil!
      return InstallationStatus::InstalledByProbe.new(item.key) if File.exists?(path)
      InstallationStatus::NotInstalled.new(item.key)
    end

    private def marker(item : StepItem) : String?
      item.step.as?(ToolchainStep).try(&.creates)
    end
  end

  # `oh-my-zsh`: the install by its entry point, each plugin and theme by the
  # commit it is checked out at.
  #
  # Ahead of `PathProbe`, which would call a plugin directory installed for
  # merely existing — at whatever commit a hand-run `git clone` left it.
  class OhMyZshProbe < Probe
    def supports?(item : StepItem) : Bool
      item.item_type.oh_my_zsh? && !configured_check?(item) && item.step.is_a?(OhMyZshStep)
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      step = item.step.as(OhMyZshStep)
      addon = step.addon_at(item.key)
      return installation(step, item) unless addon

      checkout = AddonCheckout.new(item.key, runner)
      return InstallationStatus::NotInstalled.new(item.key) unless checkout.repository?
      return InstallationStatus::Unknown.new(item.key, "git is not on PATH") unless runner.command_exists?("git")

      head = checkout.head
      return InstallationStatus::Unknown.new(item.key, "could not read HEAD") unless head
      # A checkout at another commit is not the configured item, the same
      # reading `GitRepoProbe` gives.
      return InstallationStatus::NotInstalled.new(item.key) unless head == addon.ref
      InstallationStatus::InstalledByProbe.new(item.key, head[0, 7])
    end

    private def installation(step : OhMyZshStep, item : StepItem) : InstallationStatus
      return InstallationStatus::InstalledByProbe.new(item.key) if OhMyZshExecutor.installed?(step)
      InstallationStatus::NotInstalled.new(item.key)
    end
  end
end
