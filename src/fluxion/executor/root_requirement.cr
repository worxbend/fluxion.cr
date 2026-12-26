require "yaml"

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
      return file_needs_root?(step, item) if step.is_a?(FileWriteStep)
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

    # Answered by the writer, from the branches it takes itself: where the
    # file goes was the only thing asked here, so a file handed to another
    # owner inside the user's own home got no password prompt and failed on
    # `sudo chown` in the middle of the run.
    private def self.file_needs_root?(step : FileWriteStep, item : StepItem) : Bool
      file = step.files.find { |candidate| candidate.item_key == item.key }
      return false unless file

      FileWriter.escalates?(file)
    end

    # sudo as a command word, however it is reached: after whitespace or an
    # operator, inside quotes (`bash -c "sudo pacman -Sy"`), by path
    # (`/usr/bin/sudo`), assigned to a variable (`SUDO=sudo`). Bounded on
    # both sides by anything that cannot be part of a name, so `pseudo`,
    # `sudoers` and `--no-sudo-here` are not it.
    #
    # The left boundary used to be whitespace or a shell operator, which
    # missed every spelling above: no password was asked for, and the script
    # was ended a few seconds in for trying to ask by itself.
    SUDO_WORD = /(?<![A-Za-z0-9_.-])sudo(?![A-Za-z0-9_.-])/

    # Tools that call sudo themselves when they are done building: the reason
    # the AUR kinds count as needing root, written out in a script instead.
    SUDO_CALLER = /(?<![A-Za-z0-9_.\/-])(?:yay|paru|makepkg\s+(?:\S+\s+)*-\w*[si])(?![A-Za-z0-9_.-])/

    # Whether shell text calls sudo, as far as reading it can tell.
    #
    # Lines that are only a comment are left out first: "# no sudo needed
    # here" asked for a password. A trailing comment is not — telling one
    # from a `#` inside quotes takes a shell parser — so the scan still errs
    # towards yes.
    def self.shell_calls_sudo?(text : String) : Bool
      code = text.each_line.reject(&.lstrip.starts_with?('#')).join('\n')
      SUDO_WORD.matches?(code) || SUDO_CALLER.matches?(code)
    end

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
      text.try { |body| shell_calls_sudo?(body) } || false
    end

    # The delegated tools escalate by themselves: binstaller runs `sudo ln`
    # for a symlink its config marks `sudo: true`, dotbot runs whatever its
    # `shell:` directives say. The item's key is the config it stands for.
    private def self.delegated_config_calls_sudo?(step : Step, item : StepItem) : Bool
      return false unless step.delegated_configs.includes?(item.key)

      readable_text(item.key).try { |body| config_calls_sudo?(body) } || false
    end

    # Read as the YAML it is, not as text: a mapping that says `sudo: true`,
    # or a string anywhere in it that is shell calling sudo. The schema is
    # the tool's and is not interpreted — but parsed, a comment is no longer
    # part of the document, and `sudo: true` is a key and a boolean rather
    # than a line that happens to look like one.
    #
    # A file that does not parse is scanned as text, erring towards yes: the
    # tool will have its own say about a broken config when it runs.
    def self.config_calls_sudo?(text : String) : Bool
      YAML.parse_all(text).any? { |document| node_calls_sudo?(document) }
    rescue YAML::ParseException
      shell_calls_sudo?(text) || text.matches?(/^\s*sudo:\s*true\b/m)
    end

    private def self.node_calls_sudo?(node : YAML::Any) : Bool
      if mapping = node.as_h?
        mapping.any? do |key, value|
          (key.as_s? == "sudo" && value.as_bool? == true) || node_calls_sudo?(value)
        end
      elsif list = node.as_a?
        list.any? { |entry| node_calls_sudo?(entry) }
      else
        node.as_s?.try { |text| shell_calls_sudo?(text) } || false
      end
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
      Sudo.invocation?(argv) || argv.any? { |word| shell_calls_sudo?(word) }
    end
  end
end
