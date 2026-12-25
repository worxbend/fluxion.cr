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
        executor.items(step).any? { |item| needs_root?(step, item, executor) && pending.call(item) }
      end

      new(needing.map(&.name))
    end

    def self.of(steps : Array(Step), executors : ExecutorRegistry) : RootRequirement
      of(steps, executors) { true }
    end

    def self.needs_root?(step : Step, item : StepItem, executor : StepExecutor) : Bool
      return true if escalates_itself?(step) || writes_system_configuration?(step)
      return outside_reach?(step, item) if step.is_a?(FileWriteStep)
      return true if step.is_a?(ShellScriptStep) && inline_sudo?(step, item)

      executor.commands(step, item).any? { |command| mentions_sudo?(command.argv) }
    rescue Error
      # The step cannot even say what it would run. It will fail on its own
      # terms when it is reached; asking for a password on its behalf would
      # only delay that.
      false
    end

    # paru and yay refuse to run as root and call `sudo pacman` themselves
    # once the build is done, so no command of Fluxion's carries the marker.
    private def self.escalates_itself?(step : Step) : Bool
      step.item_package_manager.try(&.aur?) || false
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

    # An inline script is written to a temporary file when it runs, so its
    # text is in no argv.
    private def self.inline_sudo?(step : ShellScriptStep, item : StepItem) : Bool
      script = step.scripts.find { |candidate| candidate.name == item.key }
      script.try(&.content).try { |text| SUDO_WORD.matches?(text) } || false
    end

    private def self.mentions_sudo?(argv : Array(String)) : Bool
      Sudo.invocation?(argv) || argv.any? { |word| SUDO_WORD.matches?(word) }
    end
  end
end
