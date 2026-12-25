module Fluxion::Executor
  # Which of the steps about to run need root.
  #
  # Asked before anything runs, so the password prompt — or the refusal, where
  # nobody can answer one — comes first rather than twenty minutes in, and so
  # a run that needs no root never goes near sudo at all.
  #
  # Read from what the executors would run rather than declared per kind: the
  # `sudo` marker on a command is already the single statement of "this needs
  # root", and a second table would drift from it. The few things with no
  # marker to read are named here instead.
  #
  # It errs towards yes. A step wrongly counted costs one password prompt; a
  # step wrongly missed fails with `sudo: a password is required` in the
  # middle of the run.
  struct RootRequirement
    # Names of the steps that need root, in run order.
    getter steps : Array(String)

    def initialize(@steps : Array(String) = [] of String)
    end

    def needed? : Bool
      !@steps.empty?
    end

    # `pending` answers whether an item still has work to do; an item the host
    # already satisfies will not run, so it needs nothing.
    def self.of(steps : Array(Step), executors : ExecutorRegistry, &pending : StepItem -> Bool) : RootRequirement
      needing = steps.select do |step|
        executor = executors.for(step)
        next false unless executor
        items = executor.items(step)
        items.any? { |item| needs_root?(step, item, executor) && awaited?(item, items, pending) }
      end

      new(needing.map(&.name))
    end

    # A pre-install action — `pacman -Syu` ahead of a package list — has no
    # state of its own to be done in: it runs exactly when one of its step's
    # packages is going to be installed, so those are who is asked.
    private def self.awaited?(item : StepItem, items : Array(StepItem), pending : StepItem -> Bool) : Bool
      return pending.call(item) unless item.item_type.package_action?

      items.any? { |other| !other.item_type.package_action? && pending.call(other) }
    end

    def self.of(steps : Array(Step), executors : ExecutorRegistry) : RootRequirement
      of(steps, executors) { true }
    end

    def self.needs_root?(step : Step, item : StepItem, executor : StepExecutor) : Bool
      return true if escalates_itself?(step) || writes_system_configuration?(step)
      return outside_reach?(step, item) if step.is_a?(FileWriteStep)
      return true if step.is_a?(ShellScriptStep) && script_calls_sudo?(step, item)
      return true if delegated_config_calls_sudo?(step, item)

      executor.commands(step, item).any? { |command| mentions_sudo?(command.argv) }
    rescue Error
      # The step cannot even say what it would run. It will fail on its own
      # terms when it is reached; asking for a password on its behalf would
      # only delay that.
      false
    end

    # paru and yay refuse to run as root and call `sudo pacman` themselves
    # once the build is done, so no command of Fluxion's carries the marker.
    # Installing the helper is pacman's work too, in an argv that is only
    # decided once the host has been asked where the helper comes from.
    private def self.escalates_itself?(step : Step) : Bool
      step.is_a?(AurHelperStep) || step.item_package_manager.try(&.aur?) || false
    end

    # Repository definitions and keyrings land under /etc and /usr/share
    # through `Installer`, which picks the privileged path by itself.
    private def self.writes_system_configuration?(step : Step) : Bool
      step.is_a?(AptRepositoryStep) || step.is_a?(RpmRepositoryStep) ||
        step.is_a?(ZypperRepositoryStep) || step.is_a?(PacmanRepositoryStep) || step.is_a?(GpgKeyStep)
    end

    private def self.outside_reach?(step : FileWriteStep, item : StepItem) : Bool
      file = step.files.find { |candidate| candidate.item_key == item.key }
      return false unless file

      !File::Info.writable?(nearest_existing(File.dirname(file.destination)))
    end

    # The destination's directory may not exist yet; whoever creates it needs
    # to be able to write the nearest one that does.
    private def self.nearest_existing(directory : String) : String
      until File.exists?(directory) || directory == "/"
        directory = File.dirname(directory)
      end
      directory
    end

    # A whole word, or a word inside shell text: `bash -lc "sudo pacman -Sy"`
    # in a user's own script runs sudo just as surely, and with a session
    # alive it runs without stopping to ask.
    SUDO_WORD = /(?:^|[\s;&|(`])sudo(?:\s|$)/

    # Nobody writes a bootstrap script without a `sudo` in it somewhere, and
    # the text of a script is in no argv: an inline one is written to a
    # temporary file when it runs, and a file is only named. Missed here, the
    # script's sudo asks for the password by itself in the middle of the run
    # — from a background process group, which the terminal stops dead.
    #
    # A script fetched from a URL is not read: that is a download, and this
    # is asked before anything may touch the network. `sudo: true` on the
    # item or `policy.requireSudo: true` says it for those.
    private def self.script_calls_sudo?(step : ShellScriptStep, item : StepItem) : Bool
      script = step.scripts.find { |candidate| candidate.name == item.key }
      return false unless script

      text = script.content || script.script.try { |path| readable_text(path) }
      text.try { |body| SUDO_WORD.matches?(body) } || false
    end

    # A binstaller symlink marked `sudo: true`, as that tool's own profile
    # spells it — or `sudo` as a word, which is a dotbot `shell:` directive.
    DELEGATED_SUDO = /^\s*sudo:\s*true\b/m

    # The delegated tools escalate by themselves: binstaller runs `sudo ln`
    # for a symlink its config marks, dotbot runs whatever its `shell:`
    # directives say. Their configs are plain files, so they are read the
    # same way a script is. The item's key is the config it stands for.
    private def self.delegated_config_calls_sudo?(step : Step, item : StepItem) : Bool
      return false unless step.delegated_configs.includes?(item.key)

      readable_text(item.key).try { |body| DELEGATED_SUDO.matches?(body) || SUDO_WORD.matches?(body) } || false
    end

    # Larger than any script or config a person wrote; a file beyond it is
    # not read to find out.
    MAX_SCANNED_BYTES = 1_i64 * 1024 * 1024

    private def self.readable_text(path : String) : String?
      info = File.info?(path)
      return unless info && info.file? && info.size <= MAX_SCANNED_BYTES
      File.read(path)
    rescue File::Error
      nil
    end

    private def self.mentions_sudo?(argv : Array(String)) : Bool
      Sudo.invocation?(argv) || argv.any? { |word| SUDO_WORD.matches?(word) }
    end
  end
end
