require "../spec_helper"

private SHA = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
private REF = "85919cd1ffa7d2d5412f6d3fe437ebdbeeec4fc5"

private def checksum(body : String) : Fluxion::Checksum
  Fluxion::Checksum.new(Fluxion::ChecksumAlgorithm::Sha256, Digest::SHA256.hexdigest(body))
end

private class FakeFetchingToolchainExecutor < Fluxion::Executor::ToolchainExecutor
  def initialize(@transport : Fluxion::Executor::FakeHttpTransport)
    super()
  end

  protected def http_transport : Fluxion::Executor::HttpTransport
    @transport
  end
end

private class FakeFetchingOhMyZshExecutor < Fluxion::Executor::OhMyZshExecutor
  def initialize(@transport : Fluxion::Executor::FakeHttpTransport)
    super()
  end

  protected def http_transport : Fluxion::Executor::HttpTransport
    @transport
  end
end

private URL = "https://example.test/install.sh"

private def toolchain(kind : Fluxion::ToolchainKind, body : String = "echo hi\n",
                      install_args = [] of String, shell : Fluxion::ShellKind? = nil,
                      environment = [] of Fluxion::ShellEnvironmentVariable,
                      creates : String? = nil) : Fluxion::ToolchainStep
  Fluxion::ToolchainStep.new("tc", kind, URL, checksum(body),
    install_args: install_args, shell: shell, environment: environment, creates: creates)
end

private def run_toolchain(step : Fluxion::ToolchainStep, body : String = "echo hi\n",
                          runner = Fluxion::Executor::FakeShellRunner.new) : Fluxion::StepResult
  executor = FakeFetchingToolchainExecutor.new(Fluxion::Executor::FakeHttpTransport.new.on(URL, body))
  executor.execute(step, executor.items(step).first, runner) { }
end

private def with_directory(& : String ->) : Nil
  directory = File.tempname("fluxion-omz")
  Dir.mkdir_p(directory)
  begin
    yield directory
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def omz(install_dir : String, addons = [] of Fluxion::OhMyZshAddon,
                keep_zshrc : Bool = true, custom_dir : String? = nil) : Fluxion::OhMyZshStep
  Fluxion::OhMyZshStep.new("omz", "a" * 40, checksum("installer"), install_dir,
    addons: addons, keep_zshrc: keep_zshrc, custom_dir: custom_dir)
end

private def run_omz(step : Fluxion::OhMyZshStep, runner : Fluxion::Executor::FakeShellRunner,
                    key : String? = nil) : Fluxion::StepResult
  transport = Fluxion::Executor::FakeHttpTransport.new
    .on(Fluxion::Executor::OhMyZshExecutor.installer_url(step), "installer")
  executor = FakeFetchingOhMyZshExecutor.new(transport)
  item = executor.items(step).find! { |candidate| key.nil? || candidate.key == key }
  executor.execute(step, item, runner) { }
end

private def addon(name : String = "zsh-autosuggestions",
                  url : String = "https://github.com/zsh-users/zsh-autosuggestions") : Fluxion::OhMyZshAddon
  Fluxion::OhMyZshAddon.new(Fluxion::OhMyZshAddon::Kind::Plugin, name, url, REF)
end

describe Fluxion::Executor::ToolchainExecutor do
  it "runs rustup-init unattended even when the profile forgot -y" do
    # stdin is closed: without the flag the installer stops at its first
    # question, so there is no run in which leaving it out could work.
    runner = Fluxion::Executor::FakeShellRunner.new
    run_toolchain(toolchain(Fluxion::ToolchainKind::Rustup, install_args: ["--profile", "minimal"]), runner: runner)

    argv = runner.argv.first
    argv.first.should eq("sh")
    argv[2..].should eq(["-y", "--profile", "minimal"])
  end

  it "does not repeat a flag the profile already gave" do
    step = toolchain(Fluxion::ToolchainKind::Rustup, install_args: ["-y", "--no-modify-path"])
    step.effective_args.should eq(["-y", "--no-modify-path"])
  end

  it "runs the SDKMAN and nvm installers with bash, which is what they are written in" do
    # `sh` is bash on Arch and dash on Debian; the script only works in one.
    toolchain(Fluxion::ToolchainKind::Sdkman).interpreter.should eq(Fluxion::ShellKind::Bash)
    toolchain(Fluxion::ToolchainKind::Nvm).interpreter.should eq(Fluxion::ShellKind::Bash)
    toolchain(Fluxion::ToolchainKind::Generic).interpreter.should eq(Fluxion::ShellKind::Sh)
    toolchain(Fluxion::ToolchainKind::Generic, shell: Fluxion::ShellKind::Bash)
      .interpreter.should eq(Fluxion::ShellKind::Bash)
  end

  it "tells each installer where to install, and lets the profile's env override it" do
    runner = Fluxion::Executor::FakeShellRunner.new
    step = toolchain(Fluxion::ToolchainKind::Rustup, environment: [
      Fluxion::ShellEnvironmentVariable.new("CARGO_HOME", "/opt/cargo"),
      Fluxion::ShellEnvironmentVariable.new("RUSTUP_DIST_SERVER", "https://mirror.test"),
    ])
    run_toolchain(step, runner: runner)

    env = runner.commands.first.env
    env["CARGO_HOME"].should eq("/opt/cargo")
    env["RUSTUP_HOME"].should eq(File.join(Fluxion::Host.home, ".rustup"))
    env["RUSTUP_DIST_SERVER"].should eq("https://mirror.test")
  end

  it "names both digests and the fix when the installer changed upstream" do
    runner = Fluxion::Executor::FakeShellRunner.new
    result = run_toolchain(toolchain(Fluxion::ToolchainKind::Rustup, "reviewed"), "changed", runner)

    message = result.as(Fluxion::StepResult::Failure).error_message
    message.should contain("pinned sha256: #{Digest::SHA256.hexdigest("reviewed")}")
    message.should contain("served sha256: #{Digest::SHA256.hexdigest("changed")}")
    message.should contain("fluxion pin --write")
    runner.commands.should be_empty
  end

  it "runs an installer that carries its payload with it" do
    # Miniforge's installer is a shell header with a 130 MB archive behind it.
    # Under the one-megabyte ceiling installers used to be fetched with, it
    # failed as "exceeds the maximum size" before its digest was ever looked at.
    body = "#!/bin/sh\nexit 0\n" + "x" * (2 * 1024 * 1024)
    runner = Fluxion::Executor::FakeShellRunner.new
    step = toolchain(Fluxion::ToolchainKind::Generic, body, install_args: ["-b"], shell: Fluxion::ShellKind::Bash)

    result = run_toolchain(step, body, runner)

    result.should be_a(Fluxion::StepResult::Success)
    runner.argv.first.first.should eq("bash")
    runner.argv.first.last.should eq("-b")
  end

  it "re-runs when the installer is re-pinned" do
    one = Fluxion::State::Fingerprint.of(Fluxion::Phase.new("p",
      [toolchain(Fluxion::ToolchainKind::Rustup, "a")] of Fluxion::Step))
    two = Fluxion::State::Fingerprint.of(Fluxion::Phase.new("p",
      [toolchain(Fluxion::ToolchainKind::Rustup, "b")] of Fluxion::Step))
    one.should_not eq(two)
  end
end

describe Fluxion::Executor::ToolchainProbe do
  it "answers from the file the installer leaves behind" do
    with_directory do |directory|
      marker = File.join(directory, "bin", "rustup")
      step = toolchain(Fluxion::ToolchainKind::Rustup, creates: marker)
      item = Fluxion::StepItem.new("tc", "tc", Fluxion::ItemType::Toolchain, step: step)
      probe = Fluxion::Executor::ToolchainProbe.new
      runner = Fluxion::Executor::FakeShellRunner.new

      probe.supports?(item).should be_true
      probe.probe(item, runner).should be_a(Fluxion::InstallationStatus::NotInstalled)

      Dir.mkdir_p(File.dirname(marker))
      File.write(marker, "")
      probe.probe(item, runner).installed?.should be_true
    end
  end

  it "does not claim a generic installer that declared nothing to look for" do
    item = Fluxion::StepItem.new("tc", "tc", Fluxion::ItemType::Toolchain,
      step: toolchain(Fluxion::ToolchainKind::Generic))
    Fluxion::Executor::ToolchainProbe.new.supports?(item).should be_false
  end
end

describe Fluxion::Executor::OhMyZshExecutor do
  it "keeps an existing zshrc, and leaves the shell and the login shell alone" do
    with_directory do |directory|
      runner = Fluxion::Executor::FakeShellRunner.new.available("zsh", "git")
      run_omz(omz(File.join(directory, "omz")), runner).should be_a(Fluxion::StepResult::Success)

      env = runner.commands.first.env
      env["KEEP_ZSHRC"].should eq("yes")
      env["RUNZSH"].should eq("no")
      env["CHSH"].should eq("no")
      env["ZSH"].should eq(File.join(directory, "omz"))
    end
  end

  it "replaces the zshrc only when the profile asks for that" do
    with_directory do |directory|
      runner = Fluxion::Executor::FakeShellRunner.new.available("zsh", "git")
      run_omz(omz(File.join(directory, "omz"), keep_zshrc: false), runner)
      runner.commands.first.env["KEEP_ZSHRC"].should eq("no")
    end
  end

  it "does nothing over an existing install instead of failing on it" do
    # Upstream's installer refuses a directory that exists, so a second apply
    # used to exit 5.
    with_directory do |directory|
      File.write(File.join(directory, "oh-my-zsh.sh"), "")
      runner = Fluxion::Executor::FakeShellRunner.new.available("zsh", "git")

      result = run_omz(omz(directory), runner)

      result.should be_a(Fluxion::StepResult::Skipped)
      runner.commands.should be_empty
    end
  end

  it "names the missing prerequisite before downloading anything" do
    with_directory do |directory|
      runner = Fluxion::Executor::FakeShellRunner.new.available("git")
      result = run_omz(omz(File.join(directory, "omz")), runner)

      result.as(Fluxion::StepResult::Failure).error_message.should contain("zsh is not installed")
      runner.commands.should be_empty
    end
  end

  describe "plugins and themes" do
    it "tracks each one as an item under the custom directory" do
      step = omz("/home/me/.oh-my-zsh", [addon,
                                         Fluxion::OhMyZshAddon.new(Fluxion::OhMyZshAddon::Kind::Theme, "p10k", "https://example.test/p10k", REF)])

      step.items.map(&.key).should eq([
        "/home/me/.oh-my-zsh",
        "/home/me/.oh-my-zsh/custom/plugins/zsh-autosuggestions",
        "/home/me/.oh-my-zsh/custom/themes/p10k",
      ])
    end

    it "honours a custom directory outside the install" do
      step = omz("/home/me/.oh-my-zsh", [addon], custom_dir: "/home/me/.zsh-custom")
      step.items.last.key.should eq("/home/me/.zsh-custom/plugins/zsh-autosuggestions")
    end

    it "clones at the pinned commit, fetched by name" do
      with_directory do |directory|
        step = omz(directory, [addon])
        path = File.join(directory, "custom", "plugins", "zsh-autosuggestions")
        runner = Fluxion::Executor::FakeShellRunner.new

        run_omz(step, runner, path).should be_a(Fluxion::StepResult::Success)

        commands = runner.argv.map(&.join(' '))
        commands[0].should eq("git init --quiet -- #{path}")
        commands[1].should contain("remote add origin https://github.com/zsh-users/zsh-autosuggestions")
        commands[2].should contain("fetch --quiet --depth 1 origin #{REF}")
        commands[3].should contain("checkout --quiet --detach #{REF}")
      end
    end

    it "moves a clean hand-made clone of the same repository to the pin" do
      with_directory do |directory|
        step = omz(directory, [addon])
        path = File.join(directory, "custom", "plugins", "zsh-autosuggestions")
        Dir.mkdir_p(File.join(path, ".git"))
        runner = Fluxion::Executor::FakeShellRunner.new
          .on("rev-parse", 0, "1111111111111111111111111111111111111111\n")
          .on("remote get-url", 0, "https://github.com/zsh-users/zsh-autosuggestions.git\n")
          .on("status --porcelain", 0, "")

        run_omz(step, runner, path).should be_a(Fluxion::StepResult::Success)

        runner.ran?("git init").should be_false
        runner.ran?("fetch --quiet --depth 1 origin #{REF}").should be_true
        runner.ran?("checkout --quiet --detach #{REF}").should be_true
      end
    end

    it "leaves a checkout with local changes alone and says how to proceed" do
      with_directory do |directory|
        step = omz(directory, [addon])
        path = File.join(directory, "custom", "plugins", "zsh-autosuggestions")
        Dir.mkdir_p(File.join(path, ".git"))
        runner = Fluxion::Executor::FakeShellRunner.new
          .on("rev-parse", 0, "1111111111111111111111111111111111111111\n")
          .on("remote get-url", 0, "https://github.com/zsh-users/zsh-autosuggestions\n")
          .on("status --porcelain", 0, " M zsh-autosuggestions.zsh\n")

        result = run_omz(step, runner, path)

        result.as(Fluxion::StepResult::Failure).error_message.should contain("has local changes")
        runner.ran?("fetch").should be_false
      end
    end

    it "refuses a checkout of some other repository" do
      with_directory do |directory|
        step = omz(directory, [addon])
        path = File.join(directory, "custom", "plugins", "zsh-autosuggestions")
        Dir.mkdir_p(File.join(path, ".git"))
        runner = Fluxion::Executor::FakeShellRunner.new
          .on("rev-parse", 0, "1111111111111111111111111111111111111111\n")
          .on("remote get-url", 0, "https://github.com/someone/fork\n")

        result = run_omz(step, runner, path)

        result.as(Fluxion::StepResult::Failure).error_message.should contain("someone/fork")
        runner.ran?("fetch").should be_false
      end
    end

    it "skips one already at the pin" do
      with_directory do |directory|
        step = omz(directory, [addon])
        path = File.join(directory, "custom", "plugins", "zsh-autosuggestions")
        Dir.mkdir_p(File.join(path, ".git"))
        runner = Fluxion::Executor::FakeShellRunner.new.on("rev-parse", 0, "#{REF}\n")

        run_omz(step, runner, path).should be_a(Fluxion::StepResult::Skipped)
      end
    end
  end
end

describe Fluxion::Executor::OhMyZshProbe do
  it "reads the install by its entry point, not by the directory existing" do
    with_directory do |directory|
      step = omz(directory)
      item = Fluxion::StepItem.new("omz", directory, Fluxion::ItemType::OhMyZsh, step: step)
      probe = Fluxion::Executor::OhMyZshProbe.new
      runner = Fluxion::Executor::FakeShellRunner.new

      probe.probe(item, runner).should be_a(Fluxion::InstallationStatus::NotInstalled)
      File.write(File.join(directory, "oh-my-zsh.sh"), "")
      probe.probe(item, runner).installed?.should be_true
    end
  end

  it "counts a plugin at another commit as missing" do
    with_directory do |directory|
      step = omz(directory, [addon])
      path = File.join(directory, "custom", "plugins", "zsh-autosuggestions")
      Dir.mkdir_p(File.join(path, ".git"))
      item = Fluxion::StepItem.new("omz", path, Fluxion::ItemType::OhMyZsh, step: step)
      probe = Fluxion::Executor::OhMyZshProbe.new

      stale = Fluxion::Executor::FakeShellRunner.new.available("git")
        .on("rev-parse", 0, "1111111111111111111111111111111111111111\n")
      probe.probe(item, stale).should be_a(Fluxion::InstallationStatus::NotInstalled)

      pinned = Fluxion::Executor::FakeShellRunner.new.available("git").on("rev-parse", 0, "#{REF}\n")
      probe.probe(item, pinned).installed?.should be_true
    end
  end

  it "is the probe the default registry picks for an oh-my-zsh plugin" do
    # `PathProbe` would call the directory installed for merely existing.
    with_directory do |directory|
      step = omz(directory, [addon])
      path = File.join(directory, "custom", "plugins", "zsh-autosuggestions")
      Dir.mkdir_p(path)
      item = Fluxion::StepItem.new("omz", path, Fluxion::ItemType::OhMyZsh, step: step)

      status = Fluxion::Executor::ProbeRegistry.default.probe(item, Fluxion::Executor::FakeShellRunner.new)
      status.should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end
end
