module Fluxion::Executor
  # Answers for a delegated step by asking its tool what it would do.
  #
  # Fluxion does not read these configs — the schemas belong to binstaller,
  # dotbot-go and the Nerd Fonts installer — so it cannot know from the file
  # what a step puts on the host. The tools can: each has a read-only mode
  # that prints the plan. The probe runs that mode and checks the plan against
  # the filesystem, which is the only way `status` can say anything but
  # "unknown" about these kinds, and the only thing that stops a second
  # `apply` from downloading every binary and every font family again.
  #
  # Three limits, deliberately:
  #
  # * The plan's text is read, so a release that words it differently yields
  #   "unknown" rather than a guess. The pinned releases are the ones these
  #   patterns were written against.
  # * Presence is checked, not version. Whether the config has changed since
  #   it was applied is the step's `content_digest`, which state records.
  # * A step with its own `probeCommand` keeps it: the user's answer wins.
  abstract class DelegatedToolProbe < Probe
    # Longer than a package query: the tool may have to be fetched first, and
    # binstaller resolves versions over the network while it plans.
    TIMEOUT = 1.minute

    abstract def executor : DelegatedToolExecutor
    abstract def item_type : ItemType

    # The tool's verdict on its own plan, given what it printed.
    protected abstract def interpret(item : StepItem, plan : String) : InstallationStatus

    def supports?(item : StepItem) : Bool
      item.item_type == item_type && !item.step.nil? && !configured_check?(item)
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      step = item.step.not_nil!
      unless File.file?(item.key)
        return InstallationStatus::Unknown.new(item.key, "config not found: #{item.key}")
      end

      result = broker(runner).borrow(executor.spec) do |executable|
        runner.run(Command.new(plan_argv(step, item.key, executable), timeout: TIMEOUT))
      end
      return refused(item, result) unless result.success?

      interpret(item, result.stdout)
    rescue error : Error
      InstallationStatus::Unknown.new(item.key, "could not ask #{executor.spec.name}: #{error.message}")
    end

    protected def plan_argv(step : Step, config : String, executable : String) : Array(String)
      executor.argv(step, config, executable, true)
    end

    protected def broker(runner : ShellRunner) : ToolBroker
      ToolBroker.new(runner)
    end

    # A plan the tool will not produce is neither "installed" nor "missing":
    # the config is broken, or the tool is not the one these flags are for.
    private def refused(item : StepItem, result : ProcessResult) : InstallationStatus
      reason = result.detail.lines.reject(&.blank?).last?.try(&.strip) || "exit #{result.exit_code}"
      InstallationStatus::Unknown.new(item.key, "#{executor.spec.name} could not plan this config: #{reason}")
    end

    private def unreadable(item : StepItem) : InstallationStatus
      InstallationStatus::Unknown.new(item.key,
        "#{executor.spec.name} printed a plan Fluxion could not read; add a probeCommand")
    end
  end

  # `dotfiles-apply`: converged when dotbot's dry run has nothing left to do.
  #
  # dotbot-go's dry run compares each link with what is on disk and prints a
  # `Would …` line only for what it would change, so an empty one is the
  # answer. `shell` directives are left out of the question: they have no
  # footprint, dotbot would "run" them every time, and counting them would
  # make every config that has one permanently missing.
  class DotbotProbe < DelegatedToolProbe
    PENDING = /\bWould /

    def executor : DelegatedToolExecutor
      DotbotExecutor.new
    end

    def item_type : ItemType
      ItemType::Dotbot
    end

    protected def plan_argv(step : Step, config : String, executable : String) : Array(String)
      super + ["--except", "shell"]
    end

    protected def interpret(item : StepItem, plan : String) : InstallationStatus
      return InstallationStatus::NotInstalled.new(item.key) if plan.matches?(PENDING)
      InstallationStatus::InstalledByProbe.new(item.key)
    end
  end

  # `nerd-fonts`: installed when every family's directory holds a font.
  #
  # The installer's dry run names each family and the directory it unpacks
  # into; it does not look at the disk, so the probe does.
  class NerdFontsProbe < DelegatedToolProbe
    FAMILY = /Would install (\S+) from \S+ into (.+)$/

    def executor : DelegatedToolExecutor
      NerdFontsExecutor.new
    end

    def item_type : ItemType
      ItemType::NerdFont
    end

    protected def interpret(item : StepItem, plan : String) : InstallationStatus
      directories = plan.each_line.compact_map { |line| FAMILY.match(line).try(&.[2].strip) }.to_a
      return unreadable(item) if directories.empty?

      return InstallationStatus::NotInstalled.new(item.key) unless directories.all? { |path| populated?(path) }
      InstallationStatus::InstalledByProbe.new(item.key)
    end

    # An empty directory is what an interrupted install leaves behind.
    private def populated?(directory : String) : Bool
      Dir.exists?(directory) && !Dir.empty?(directory)
    rescue File::Error
      false
    end
  end

  # `binstaller-profile`: installed when every executable and symlink the
  # plan lists is in place.
  #
  # binstaller's `plan` prints, per tool, the executables it will leave and
  # the `ln -sfn` it will run for each symlink — including the ones it needs
  # root for — and nothing about whether they exist. It honours `only` and
  # `skip`, so the plan is already exactly the tools this step selects.
  class BinstallerProbe < DelegatedToolProbe
    EXECUTABLE = /^\s+(\/.+) mode [0-7]{3,4}\s*$/
    SYMLINK    = /ln -sfn '([^']+)' '([^']+)'\s*$/

    def executor : DelegatedToolExecutor
      BinstallerExecutor.new
    end

    def item_type : ItemType
      ItemType::BinstallerProfile
    end

    protected def interpret(item : StepItem, plan : String) : InstallationStatus
      executables = plan.each_line.compact_map { |line| EXECUTABLE.match(line).try(&.[1]) }.to_a
      symlinks = plan.each_line.compact_map { |line| SYMLINK.match(line).try { |match| {match[1], match[2]} } }.to_a
      return unreadable(item) if executables.empty?

      present = executables.all? { |path| executable?(path) } &&
                symlinks.all? { |target, path| links_to?(path, target) }
      present ? InstallationStatus::InstalledByProbe.new(item.key) : InstallationStatus::NotInstalled.new(item.key)
    end

    private def executable?(path : String) : Bool
      info = File.info?(path)
      !info.nil? && info.file? && info.permissions.owner_execute?
    end

    private def links_to?(path : String, target : String) : Bool
      File.symlink?(path) && File.readlink(path) == target
    rescue File::Error
      false
    end
  end
end
