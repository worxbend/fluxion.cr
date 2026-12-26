module Fluxion::Executor
  # Fetching a script whose digest the profile pinned.
  #
  # Upstream installers change; that is what the pin is for. When one does,
  # the run has to stop, and the message is the whole of the user's next step:
  # which URL, what was pinned, what is being served now, and the command
  # that reviews and re-pins it. "Checksum mismatch" alone left them computing
  # a digest by hand to find out which of the two values was theirs.
  module PinnedScript
    include DownloadSupport

    protected def fetch_pinned(url : String, destination : String, pinned : Checksum) : Nil
      served = downloader(Downloader::MAX_SCRIPT_BYTES).download(url, destination)
      return if pinned.matches?(served)

      File.delete(destination) rescue nil
      raise TrustError.new(PinnedScript.changed_message(url, pinned.value, served))
    end

    def self.changed_message(url : String, pinned : String, served : String) : String
      <<-MESSAGE
        the script at #{PublicUrl.from(url)} is not the one this profile pinned
                  pinned sha256: #{pinned}
                  served sha256: #{served}
                Nothing was run. Read what changed, then re-pin with: fluxion pin --write
        MESSAGE
    end
  end

  # `toolchain` — run an upstream installer script at a pinned digest.
  #
  # The pin is what makes this safe to automate: when upstream changes the
  # script the run fails rather than executing bytes nobody reviewed.
  class ToolchainExecutor < StepExecutor
    include PinnedScript

    def supports?(step : Step) : Bool
      step.is_a?(ToolchainStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      toolchain = step.as(ToolchainStep)
      preview = ["download", PublicUrl.from(toolchain.install_script_url),
                 "verify", toolchain.sha256.value, "run", toolchain.interpreter.command]
      [Command.new(preview + toolchain.effective_args)]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      toolchain = step.as(ToolchainStep)
      started = Time.instant

      with_workspace do |workspace|
        script = File.join(workspace, "install.sh")
        sink.call("downloading #{PublicUrl.from(toolchain.install_script_url)}")
        fetch_pinned(toolchain.install_script_url, script, toolchain.sha256)

        result = runner.run(Command.new(
          [toolchain.interpreter.command, script] + toolchain.effective_args,
          env: environment(toolchain),
          timeout: toolchain.timeout,
          sensitive: toolchain.environment,
        )) { |line| sink.call(line) }

        outcome(item, result, started, "#{toolchain.toolchain} installer")
      end
    rescue error : Error
      failure(item, error)
    end

    # The kind's own variables first, so the profile's `env:` can override
    # where an installer puts things — and then has to say so in `creates:`.
    private def environment(step : ToolchainStep) : Hash(String, String)
      variables = step.toolchain.install_environment(Host.home)
      step.environment.each { |variable| variables[variable.name] = variable.value }
      variables
    end
  end

  # `oh-my-zsh` — install at an exact commit, then the custom plugins and
  # themes the profile lists.
  #
  # The commit is part of the URL, so the pinned digest describes exactly the
  # installer that will run. A branch would make the digest meaningless.
  class OhMyZshExecutor < StepExecutor
    include PinnedScript

    INSTALL_TIMEOUT = 5.minutes
    GIT_TIMEOUT     = 5.minutes
    RAW_PREFIX      = "https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/"
    INSTALLER_URL   = "#{RAW_PREFIX}%s/tools/install.sh"
    REPOSITORY      = "https://github.com/ohmyzsh/ohmyzsh"

    # What marks a finished install, as opposed to a directory that merely
    # exists.
    ENTRY_POINT = "oh-my-zsh.sh"

    # The upstream installer checks for these and stops; saying so before the
    # download names the fix instead of quoting its banner.
    REQUIRED = ["zsh", "git"]

    def supports?(step : Step) : Bool
      step.is_a?(OhMyZshStep)
    end

    def self.installer_url(step : OhMyZshStep) : String
      INSTALLER_URL % step.revision
    end

    def self.installed?(step : OhMyZshStep) : Bool
      File.file?(File.join(step.install_dir, ENTRY_POINT))
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      omz = step.as(OhMyZshStep)
      if addon = omz.addon_at(item.key)
        return clone_commands(addon, item.key)
      end

      [Command.new(["download", OhMyZshExecutor.installer_url(omz), "verify", omz.sha256.value, "run", "sh"])]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      omz = step.as(OhMyZshStep)
      if addon = omz.addon_at(item.key)
        return install_addon(step, item, addon, runner) { |line| sink.call(line) }
      end

      install(omz, item, runner) { |line| sink.call(line) }
    rescue error : Error
      failure(item, error)
    end

    # The upstream installer refuses to run over an existing directory, so a
    # second run would fail where it should do nothing. An install that is
    # already there is left exactly as it is — it updates itself.
    private def install(omz : OhMyZshStep, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      if OhMyZshExecutor.installed?(omz)
        return StepResult::Skipped.new(item.key, "already installed at #{omz.install_dir}")
      end

      if missing = REQUIRED.find { |command| !runner.command_exists?(command) }
        return StepResult::Failure.new(item.key,
          "#{missing} is not installed; install it in an earlier step (oh-my-zsh needs #{REQUIRED.join(" and ")})", 1)
      end

      started = Time.instant
      with_workspace do |workspace|
        script = File.join(workspace, "install.sh")
        sink.call("downloading oh-my-zsh installer at #{omz.revision[0, 7]}")
        fetch_pinned(OhMyZshExecutor.installer_url(omz), script, omz.sha256)

        result = runner.run(Command.new(["sh", script], env: installer_environment(omz),
          timeout: INSTALL_TIMEOUT)) { |line| sink.call(line) }
        outcome(item, result, started, "oh-my-zsh installer")
      end
    end

    # RUNZSH and CHSH: the installer would otherwise start an interactive
    # shell and change the login shell itself; both are the profile's
    # decisions, not its.
    #
    # KEEP_ZSHRC: without it an existing `~/.zshrc` is renamed to
    # `.zshrc.pre-oh-my-zsh` and replaced with a template. On a workstation
    # that file is the user's, and usually a symlink their dotfiles step just
    # made — which the installer displaced, silently, whenever it happened to
    # run second.
    #
    # What the revision pins is the installer. The checkout it makes is the
    # tip of upstream's branch, as it has to be: Oh My Zsh updates itself from
    # that branch, and a detached commit would break `omz update`.
    private def installer_environment(omz : OhMyZshStep) : Hash(String, String)
      {
        "RUNZSH"     => "no",
        "CHSH"       => "no",
        "KEEP_ZSHRC" => omz.keep_zshrc? ? "yes" : "no",
        "ZSH"        => omz.install_dir,
        "HOME"       => Host.home,
      }
    end

    # Clone at the pin, or bring an existing clean checkout to it.
    #
    # A plugin directory that is already there is the normal case on a machine
    # that was set up by hand: `git clone` at whatever HEAD was that day.
    # Refusing it would make the user delete working plugins before Fluxion
    # would manage them, so a clean checkout of the same repository is moved
    # to the pinned commit. One with local changes is not touched.
    private def install_addon(step : Step, item : StepItem, addon : OhMyZshAddon,
                              runner : ShellRunner, &sink : String ->) : StepResult
      path = item.key
      return run_commands(step, item, runner) { |line| sink.call(line) } unless File.exists?(path)

      checkout = AddonCheckout.new(path, runner)
      unless checkout.repository?
        return StepResult::Failure.new(item.key,
          "#{path} exists but is not a git checkout; move it away to let Fluxion install #{addon.name}", 1)
      end
      return StepResult::Skipped.new(item.key, "already at #{addon.ref[0, 7]}") if checkout.head == addon.ref

      if problem = checkout.reason_not_to_move(addon)
        return StepResult::Failure.new(item.key, problem, 1)
      end

      started = Time.instant
      result = run_all(checkout_commands(addon, path), runner) { |line| sink.call(line) }
      return StepResult::Success.new(item.key, Time.instant - started, addon.ref[0, 7]) unless result

      StepResult::Failure.new(item.key, result, 1, Time.instant - started)
    end

    # Runs each command, returning the first failure's message, or nil.
    private def run_all(commands : Array(Command), runner : ShellRunner, &sink : String ->) : String?
      commands.each do |command|
        result = runner.run(command) { |line| sink.call(line) }
        next if result.success?
        return "#{command.preview.join(' ')} exited #{result.exit_code}: #{FailureOutput.of(result)}"
      end
      nil
    end

    private def clone_commands(addon : OhMyZshAddon, path : String) : Array(Command)
      [
        Command.new(["git", "init", "--quiet", "--", path], timeout: GIT_TIMEOUT),
        Command.new(["git", "-C", path, "remote", "add", "origin", addon.url], timeout: GIT_TIMEOUT),
      ] + checkout_commands(addon, path)
    end

    # The commit is fetched by name rather than through a branch, so the pin
    # stays reachable after the default branch has moved on.
    private def checkout_commands(addon : OhMyZshAddon, path : String) : Array(Command)
      [
        Command.new(["git", "-c", "protocol.file.allow=never", "-C", path,
                     "fetch", "--quiet", "--depth", "1", "origin", addon.ref], timeout: GIT_TIMEOUT),
        Command.new(["git", "-c", "advice.detachedHead=false", "-C", path,
                     "checkout", "--quiet", "--detach", addon.ref], timeout: GIT_TIMEOUT),
      ]
    end
  end

  # An existing plugin or theme directory, as git describes it.
  #
  # Shared by the executor, which decides whether it may move the checkout,
  # and the probe, which only asks where it is.
  struct AddonCheckout
    TIMEOUT = 30.seconds

    def initialize(@path : String, @runner : ShellRunner)
    end

    def repository? : Bool
      File.exists?(File.join(@path, ".git"))
    end

    def head : String?
      git("rev-parse", "--verify", "HEAD").try(&.downcase)
    end

    # Why this checkout must be left alone, or nil when it can be moved to the
    # addon's commit.
    def reason_not_to_move(addon : OhMyZshAddon) : String?
      origin = git("remote", "get-url", "origin")
      unless origin && AddonCheckout.same_repository?(origin, addon.url)
        return "#{@path} is a checkout of #{origin || "an unknown repository"}, not #{addon.url}; move it away or fix the url"
      end

      changes = git("status", "--porcelain")
      return "could not read the state of #{@path}" if changes.nil?
      return if changes.empty?

      "#{@path} has local changes; commit or discard them, then apply again to move it to #{addon.ref[0, 7]}"
    end

    # `https://host/a/b`, `https://host/a/b.git` and `https://host/a/b/` are
    # one repository, and hand-made clones use all three.
    def self.same_repository?(left : String, right : String) : Bool
      normalize(left) == normalize(right)
    end

    private def self.normalize(url : String) : String
      url.strip.rstrip('/').rchop(".git").downcase
    end

    private def git(*arguments : String) : String?
      result = @runner.run(Command.new(["git", "-C", @path] + arguments.to_a,
        env: {"GIT_OPTIONAL_LOCKS" => "0"}, timeout: TIMEOUT))
      result.success? ? result.stdout.strip : nil
    end
  end
end
