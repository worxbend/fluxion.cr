module Fluxion::Executor
  # Executors for shell-facing work: the login shell, reloads, and the
  # arbitrary-command kinds — plus the shared item lookup those last ones use.
  # `default-shell` — change the login shell.
  class DefaultShellExecutor < StepExecutor
    TIMEOUT = 30.seconds

    def supports?(step : Step) : Bool
      step.is_a?(DefaultShellStep)
    end

    SHELLS_FILE = "/etc/shells"

    def initialize(@shells_file : String = SHELLS_FILE)
    end

    # Through sudo, naming the user: `chsh` run as the user asks for their
    # password on the terminal, and a bootstrap that stops to ask is one that
    # hangs. Root changing someone's shell is never asked.
    def commands(step : Step, item : StepItem) : Array(Command)
      shell = step.as(DefaultShellStep).shell_path
      [Command.new(["sudo", "chsh", "-s", shell, Host.require_target_user], timeout: TIMEOUT)]
    end

    # Setting a login shell that does not exist locks the user out of their own
    # account, so this is checked before the change rather than after.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      shell = step.as(DefaultShellStep).shell_path
      info = File.info?(shell)
      unless info && info.file? && info.permissions.owner_execute?
        return StepResult::Failure.new(item.key, "shell is not an executable file: #{shell}", 1)
      end
      unless listed?(shell)
        return StepResult::Failure.new(item.key,
          "#{shell} is not listed in #{@shells_file}, so it is not a login shell this system accepts; " \
          "installing the shell's package normally lists it — use one of the paths in that file", 1)
      end
      run_commands(step, item, runner) { |line| sink.call(line) }
    end

    # chsh run by root only warns about an unlisted shell and changes it
    # anyway; display managers, su and ftp daemons then refuse the account.
    # Exact lines, as getusershell(3) reads them — /bin/zsh and /usr/bin/zsh
    # are separate entries on purpose. A host with no such file accepts
    # anything, which is also what libc does.
    private def listed?(shell : String) : Bool
      return true unless File.file?(@shells_file)

      File.read_lines(@shells_file).any? { |line| line.strip == shell }
    rescue File::Error
      true
    end
  end

  # `shell-reload` — confirm a fresh login shell starts cleanly.
  class ShellReloadExecutor < StepExecutor
    TIMEOUT = 30.seconds

    def supports?(step : Step) : Bool
      step.is_a?(ShellReloadStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      [Command.new(step.as(ShellReloadStep).reload_argv, timeout: TIMEOUT)]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      result = run_commands(step, item, runner) { |line| sink.call(line) }
      return result unless result.is_a?(StepResult::Failure)

      shell = step.as(ShellReloadStep).shell
      StepResult::Failure.new(item.key,
        "shell init failed — check your .#{shell}rc for errors: #{result.error_message}",
        result.exit_code, result.elapsed)
    end
  end

  # A command's or script's own `creates` / `unless`: the profile's statement
  # of when the item's work is already there.
  #
  # One answer, asked from two places — the probe that decides whether the
  # item runs and is what `status`, `diff`, `plan` and the sudo preflight
  # report from, and the executor itself.
  module ShellGuard
    TIMEOUT = 30.seconds

    def self.declared?(item : ShellItemFields) : Bool
      !item.creates.nil? || !item.unless_command.nil?
    end

    # Why the item need not run, or nil when it must.
    #
    # `creates` is answered locally and costs nothing, so it is asked first;
    # `unless` costs a process.
    def self.satisfied(item : ShellItemFields, runner : ShellRunner) : String?
      if creates = item.creates
        return "#{creates} already exists" if File.exists?(creates)
      end

      if guard = item.unless_command
        result = runner.run(Command.new(
          ["/bin/bash", "-lc", guard],
          env: environment(item),
          working_dir: item.working_dir,
          timeout: TIMEOUT,
          sensitive: item.environment,
        ))
        return "unless guard matched" if result.success?
      end

      nil
    end

    def self.environment(item : ShellItemFields) : Hash(String, String)
      item.environment.to_h { |variable| {variable.name, variable.value} }
    end
  end

  # Idempotency guards and environment handling, shared by the two structured
  # item kinds.
  #
  # A module rather than a base class: the two executors find their items in
  # different collections, and inheriting would union their return types.
  module ShellItemSupport
    # Asked again here although the orchestrator has normally asked already
    # (`ShellGuardProbe`): `--force` asks no probe, and a guard is the
    # profile saying "never when this holds", which no flag overrides.
    protected def guard(item : ShellItemFields, runner : ShellRunner) : StepResult::Skipped?
      ShellGuard.satisfied(item, runner).try { |reason| StepResult::Skipped.new(item.name, reason) }
    end

    protected def environment(item : ShellItemFields) : Hash(String, String)
      ShellGuard.environment(item)
    end

    # What root's shell is asked to do with a file of secrets: export what it
    # assigns, drop the file's path from the arguments, and become the command.
    SECRETS_HAND_OVER = %(set -a; . "$1"; set +a; shift; exec "$@")

    # Stands in for the file's path where there is no file: in a preview.
    SECRETS_PREVIEW = "<secret environment>"

    # The argv for an item, with its privilege applied.
    #
    # sudo resets the environment before it runs anything, so the variables a
    # `sudo: true` item declared reached sudo and went no further: the script
    # ran as root without them, and nothing said so. They are handed over the
    # one way that survives the reset — `env NAME=value command`, with `env`
    # itself resolved by `Sudo` like any other privileged target.
    #
    # Except a secret. As an argument its value was in the process list for
    # every user of the machine for as long as the command ran, and in sudo's
    # log — the journal, usually — for good. Naming it to sudo instead
    # (`--preserve-env=NAME`) keeps it out of the process list and still puts
    # `ENV=NAME=value` in the log. So secrets travel in a file only the user
    # and root can read (`with_secrets`), which root's shell sources before
    # it becomes the command; `secrets` is that file's path.
    #
    # `strict` resolves the command that will be started to a trusted system
    # path, because `env` and `exec` would otherwise find it on PATH, and what
    # runs as root must not be decided by PATH. It raises for a command that
    # is not one, so the preview — which must be able to describe a shell an
    # earlier step has yet to install — asks without it.
    protected def privileged(item : ShellItemFields, argv : Array(String), strict : Bool,
                             secrets : String? = nil) : Array(String)
      return argv unless item.sudo?
      return ["sudo"] + argv if item.environment.empty? || argv.empty?

      secret, plain = item.environment.partition(&.sensitive?)
      target = strict ? Sudo.resolve(argv.first) : argv.first
      command = [target] + argv[1..]
      unless plain.empty?
        command = ["env"] + plain.map { |variable| "#{variable.name}=#{variable.value}" } + command
      end
      return ["sudo"] + command if secret.empty?

      # `env` is no longer the word sudo is given, so nothing else resolves it.
      command[0] = Sudo.resolve(command[0]) if strict
      ["sudo", "sh", "-c", SECRETS_HAND_OVER, "fluxion-env", secrets || SECRETS_PREVIEW] + command
    end

    # Runs a block with the path of a file holding the item's secret
    # variables, or with nil when it has none to hand across sudo.
    #
    # The file is `NAME='value'` lines, mode 0600, in a directory of its own
    # that is created exclusively at 0700 and removed with the file when the
    # block returns.
    protected def with_secrets(item : ShellItemFields, & : String? -> T) : T forall T
      secret = item.environment.select(&.sensitive?)
      return yield nil if secret.empty? || !item.sudo?

      directory = File.tempname("fluxion-env")
      Dir.mkdir(directory, 0o700)
      begin
        path = File.join(directory, "env")
        File.write(path, secret.join { |variable| "#{variable.name}=#{shell_quoted(variable.value)}\n" }, perm: 0o600)
        yield path
      ensure
        FileUtils.rm_rf(directory) rescue nil
      end
    end

    # Single quotes take everything literally but a single quote, which is
    # closed over, escaped, and opened again.
    private def shell_quoted(value : String) : String
      "'#{value.gsub("'", "'\\''")}'"
    end

    # Runs the one command an item is, and says what it printed when it fails.
    protected def run_item(key : String, command : Command, runner : ShellRunner, &sink : String ->) : StepResult
      started = Time.instant
      result = runner.run(command) { |line| sink.call(line) }
      return StepResult::Success.new(key, Time.instant - started) if command.success?(result.exit_code)

      summary = "#{command.preview.join(' ')} exited #{result.exit_code}"
      summary = "#{summary}: #{result.stderr.strip}" unless result.stderr.strip.empty?
      output = FailureOutput.of(ProcessResult.new(result.exit_code, result.stdout))
      StepResult::Failure.new(key, output.empty? ? summary : "#{summary}\n#{output}",
        result.exit_code, Time.instant - started)
    end
  end

  # The interpreter a script file names on its first line.
  #
  # Read the way the kernel reads it: the interpreter, then everything after
  # it as ONE argument. Taking only the first word turned `#!/bin/bash -e`
  # into plain bash, so a script written to stop at its first error carried
  # on; and it turned `#!/usr/bin/env bash` into `env <file>`, which makes env
  # execute the file itself and so fail on any script without the execute bit
  # although Fluxion had been told exactly which interpreter to use.
  module Shebang
    MAX_LINE = 256

    def self.read(path : String) : Array(String)?
      first = File.open(path, &.gets(MAX_LINE, chomp: true))
      return unless first && first.starts_with?("#!")

      interpreter, _, argument = first.lchop("#!").strip.partition(/\s+/)
      return if interpreter.empty?
      argument.empty? ? [interpreter] : [interpreter, argument.strip]
    rescue IO::Error
      nil
    end
  end

  # `shell-command` — inline commands and direct argv vectors.
  class ShellCommandExecutor < StepExecutor
    include ShellItemSupport

    def supports?(step : Step) : Bool
      step.is_a?(ShellCommandStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      command = find(step, item)
      return [] of Command unless command

      [command_for(command, strict: false)]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      command = find(step, item)
      return StepResult::Success.new(item.key) unless command

      if skip = guard(command, runner)
        return skip
      end
      with_secrets(command) do |secrets|
        run_item(item.key, command_for(command, strict: true, secrets: secrets), runner) { |line| sink.call(line) }
      end
    end

    # One builder for the preview and the run, so they cannot describe
    # different things.
    private def command_for(command : ShellCommandItem, strict : Bool, secrets : String? = nil) : Command
      unprivileged = command.sudo? ? command.command[1..] : command.command

      Command.new(
        privileged(command, unprivileged, strict, secrets),
        env: environment(command),
        working_dir: command.working_dir,
        timeout: command.timeout,
        success_codes: command.allowed_exit_codes.to_set,
        sensitive: command.environment,
      )
    end

    private def find(step : Step, item : StepItem) : ShellCommandItem?
      step.as(ShellCommandStep).commands.find { |command| command.name == item.key }
    end
  end

  # `shell-script` — run a local or verified remote script.
  class ShellScriptExecutor < StepExecutor
    include ShellItemSupport
    include PinnedScript

    def supports?(step : Step) : Bool
      step.is_a?(ShellScriptStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      script = find(step, item)
      return [] of Command unless script

      [command_for(step.as(ShellScriptStep), script, source_preview(script), strict: false)]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      scripts = step.as(ShellScriptStep)
      script = find(step, item)
      return StepResult::Success.new(item.key) unless script

      # Guards first, so a script that is already satisfied is never fetched or
      # written. This used to sit after the remote check, which meant a
      # `creates:` that was already present still paid for the download.
      if skip = guard(script, runner)
        return skip
      end

      with_workspace do |workspace|
        path = case
               when script.inline? then write_inline(script, workspace)
               when script.remote? then fetch_remote(script, workspace)
               else                     script.script
               end

        unless path && File.exists?(path)
          return StepResult::Failure.new(item.key, "script not found: #{path}", 1)
        end

        with_secrets(script) do |secrets|
          command = command_for(scripts, script, path, strict: true, secrets: secrets)
          run_item(item.key, command, runner) { |line| sink.call(line) }
        end
      end
    rescue error : Error
      failure(item, error)
    end

    # One builder for the preview and the run, so they cannot describe
    # different things.
    private def command_for(step : ShellScriptStep, script : ShellScriptItem, path : String,
                            strict : Bool, secrets : String? = nil) : Command
      argv = interpreter(step, script, path) + [path] + script.args

      Command.new(
        privileged(script, argv, strict, secrets),
        env: environment(script),
        working_dir: script.working_dir,
        timeout: script.timeout,
        success_codes: script.allowed_exit_codes.to_set,
        sensitive: script.environment,
      )
    end

    # What the preview names as the script, when there is no local file yet.
    private def source_preview(script : ShellScriptItem) : String
      return PublicUrl.from(script.url || "") if script.remote?
      return "<inline #{script.name}>" if script.inline?
      script.script || script.name
    end

    # Declared shell wins, then the step's, then a local file's shebang, then
    # bash.
    #
    # The shebang is consulted for a `script:` source ONLY, because that is the
    # only one whose bytes exist when the preview is built. Reading it for a
    # remote script made `plan` say bash while the run picked whatever the
    # fetched file declared — a preview describing something other than what
    # runs, which is the one thing this codebase says it will not do. An inline
    # body has no shebang at all, which is why the parser requires `shell:`
    # there. Declare `shell:` on a remote script to choose its interpreter.
    #
    # A declared shell reaches argv as the bare name so `sudo` resolves it
    # against the root-owned system directories rather than a hardcoded path.
    #
    # The file is always handed to the interpreter as an argument, never
    # executed itself, so whether it carries the execute bit does not matter.
    private def interpreter(step : ShellScriptStep, script : ShellScriptItem, path : String) : Array(String)
      if shell = step.shell_for(script)
        return [shell.command]
      end

      return ["/bin/bash"] unless script.script && File.file?(path)
      Shebang.read(path) || ["/bin/bash"]
    end

    # An inline body becomes a file in the run's private 0700 workspace, at
    # mode 0500. Never `[shell, "-lc", body]`: a body passed as an argument
    # shows up in process listings, and `$0`/`$@` would not behave as a script.
    private def write_inline(script : ShellScriptItem, workspace : String) : String
      path = File.join(workspace, "#{script.name.gsub(/[^A-Za-z0-9._-]/, "_")}.sh")
      File.write(path, script.content)
      File.chmod(path, 0o500)
      path
    end

    # A remote script is downloaded and digest-verified before it is run —
    # which is what the `sha256` the parser insists on is for.
    private def fetch_remote(script : ShellScriptItem, workspace : String) : String
      url = script.url.not_nil!
      digest = script.sha256.not_nil!
      path = File.join(workspace, "remote.sh")

      fetch_pinned(url, path, digest)
      File.chmod(path, 0o500)
      path
    end

    private def find(step : Step, item : StepItem) : ShellScriptItem?
      step.as(ShellScriptStep).scripts.find { |script| script.name == item.key }
    end
  end

  # `assert` — require a host condition before continuing.
  class AssertExecutor < StepExecutor
    TIMEOUT = 5.minutes

    def supports?(step : Step) : Bool
      step.is_a?(AssertStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      assert = step.as(AssertStep)
      [Command.new(assert.argv, working_dir: assert.working_dir, timeout: TIMEOUT)]
    end

    # The configured message replaces the command output: it is written for
    # someone who has to go fix the machine, not for a debugging session.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      result = run_commands(step, item, runner) { |line| sink.call(line) }
      return result unless result.is_a?(StepResult::Failure)
      StepResult::Failure.new(item.key, step.as(AssertStep).message, result.exit_code, result.elapsed)
    end
  end

  # `manual` — a human checkpoint.
  class ManualExecutor < StepExecutor
    TIMEOUT = 5.minutes

    def supports?(step : Step) : Bool
      step.is_a?(ManualStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      probe = step.probe_command
      return [] of Command unless probe
      [Command.new(["/bin/bash", "-lc", probe], timeout: TIMEOUT)]
    end

    # Without a probe there is no way to know the human did the thing, so the
    # step fails with its message rather than silently passing.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &_sink : String ->) : StepResult
      manual = step.as(ManualStep)
      # The command comes from `commands` rather than being rebuilt here, so the
      # preview and the run cannot describe different things — which is the
      # whole reason previews are generated from the same method as the run.
      command = commands(step, item).first?
      unless command
        return StepResult::Failure.new(item.key, "Manual step required: #{manual.message}", 2)
      end

      result = runner.run(command)
      return StepResult::Success.new(item.key, result.elapsed) if result.success?
      StepResult::Failure.new(item.key, manual.message, result.exit_code, result.elapsed)
    end
  end
end
