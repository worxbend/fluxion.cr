require "../spec_helper"

# `shell-scripts` gained an explicit interpreter, an inline body, and a remote
# path that actually runs. The interpreter used to be sniffed from the file's
# shebang with no way to state it.
private def script_step(scripts : Array(Fluxion::ShellScriptItem),
                        shell : Fluxion::ShellKind? = nil) : Fluxion::ShellScriptStep
  Fluxion::ShellScriptStep.new("setup", scripts, shell: shell)
end

private def argv_for(step : Fluxion::ShellScriptStep) : Array(String)
  executor = Fluxion::Executor::ShellScriptExecutor.new
  executor.commands(step, executor.items(step).first).first.preview
end

private def run(step : Fluxion::ShellScriptStep,
                runner = Fluxion::Executor::FakeShellRunner.new) : Fluxion::StepResult
  executor = Fluxion::Executor::ShellScriptExecutor.new
  executor.execute(step, executor.items(step).first, runner) { }
end

# Reads the secrets file while the command "runs": it is gone afterwards.
private class SecretsReadingRunner < Fluxion::Executor::FakeShellRunner
  getter secrets : String?
  getter mode : Int32?

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    if index = command.argv.index("fluxion-env")
      path = command.argv[index + 1]
      @secrets = File.read(path)
      @mode = File.info(path).permissions.value.to_i
    end
    super(command, &sink)
  end
end

describe Fluxion::Executor::ShellScriptExecutor do
  describe "interpreter selection" do
    it "uses the item's shell when it names one" do
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "s", script: "/tmp/s.sh", shell: Fluxion::ShellKind::Zsh)])

      argv_for(step).first.should eq("zsh")
    end

    it "falls back to the step's shell" do
      step = script_step([Fluxion::ShellScriptItem.new(name: "s", script: "/tmp/s.sh")],
        shell: Fluxion::ShellKind::Sh)

      argv_for(step).first.should eq("sh")
    end

    it "lets an item override the step" do
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "s", script: "/tmp/s.sh", shell: Fluxion::ShellKind::Bash)],
        shell: Fluxion::ShellKind::Zsh)

      argv_for(step).first.should eq("bash")
    end

    it "passes the bare name, not an absolute path" do
      # Under `sudo`, `Sudo.resolve` scans the root-owned system directories
      # itself; hardcoding /bin/zsh fails on a host where zsh lives elsewhere.
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "s", script: "/tmp/s.sh", shell: Fluxion::ShellKind::Zsh)])

      argv_for(step).first.should_not contain("/")
    end

    it "reads the shebang when no shell is declared" do
      ProfileHelpers.with_profile("#!/usr/bin/env python3\nprint('hi')\n", "s.py") do |path|
        step = script_step([Fluxion::ShellScriptItem.new(name: "s", script: path)])
        # The interpreter env is asked for, and then the file as an argument:
        # `env <file>` would make env execute the file itself, which needs
        # the execute bit Fluxion never asked the user to set.
        argv_for(step).should eq(["/usr/bin/env", "python3", path])
      end
    end

    it "keeps the shebang's argument" do
      # `#!/bin/bash -e` without its `-e` carries on past the first failure.
      ProfileHelpers.with_profile("#!/bin/bash -e\nfalse\n", "s.sh") do |path|
        step = script_step([Fluxion::ShellScriptItem.new(name: "s", script: path, args: ["one"])])
        argv_for(step).should eq(["/bin/bash", "-e", path, "one"])
      end
    end

    it "passes everything after the interpreter as one argument, as the kernel does" do
      ProfileHelpers.with_profile("#!/usr/bin/env -S bash -eu\n", "s.sh") do |path|
        Fluxion::Executor::Shebang.read(path).should eq(["/usr/bin/env", "-S bash -eu"])
      end
    end

    it "reads no interpreter from a file without a shebang" do
      ProfileHelpers.with_profile("echo hi\n", "s.sh") do |path|
        Fluxion::Executor::Shebang.read(path).should be_nil
      end
    end

    it "falls back to bash when there is no shebang and no declaration" do
      ProfileHelpers.with_profile("echo hi\n", "s.sh") do |path|
        step = script_step([Fluxion::ShellScriptItem.new(name: "s", script: path)])
        argv_for(step).first.should eq("/bin/bash")
      end
    end
  end

  describe "inline content" do
    it "writes the body and runs it as a file" do
      # Never `[shell, "-lc", body]`: a body passed as an argument shows up in
      # process listings, and `$0`/`$@` would not behave as a script.
      runner = Fluxion::Executor::FakeShellRunner.new
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "linger", content: "echo hi\n", shell: Fluxion::ShellKind::Bash)])

      run(step, runner).should be_a(Fluxion::StepResult::Success)
      argv = runner.argv.first
      argv.first.should eq("bash")
      argv[1].should end_with(".sh")
      argv.should_not contain("-lc")
    end

    it "names the body in the preview rather than a path that does not exist yet" do
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "linger", content: "echo hi\n", shell: Fluxion::ShellKind::Bash)])

      argv_for(step).should contain("<inline linger>")
    end

    it "passes args through to the body" do
      runner = Fluxion::Executor::FakeShellRunner.new
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "linger", content: "echo \"$1\"\n", shell: Fluxion::ShellKind::Bash,
        args: ["someone"])])

      run(step, runner)
      runner.argv.first.last.should eq("someone")
    end

    it "changes the phase fingerprint when the body is edited" do
      # The body lives in the profile but in no item key, so nothing else in
      # the fingerprint would see it change.
      before = Fluxion::State::Fingerprint.of(Fluxion::Phase.new("p",
        [script_step([Fluxion::ShellScriptItem.new(name: "s", content: "echo one\n",
          shell: Fluxion::ShellKind::Bash)])] of Fluxion::Step))
      after = Fluxion::State::Fingerprint.of(Fluxion::Phase.new("p",
        [script_step([Fluxion::ShellScriptItem.new(name: "s", content: "echo two\n",
          shell: Fluxion::ShellKind::Bash)])] of Fluxion::Step))

      after.should_not eq(before)
    end
  end

  describe "guards" do
    it "skips before writing or fetching anything" do
      # `creates` used to be checked after the remote branch, so an already
      # satisfied script still paid for the download.
      ProfileHelpers.with_profile("", "present") do |existing|
        runner = Fluxion::Executor::FakeShellRunner.new
        step = script_step([Fluxion::ShellScriptItem.new(
          name: "s", content: "echo hi\n", shell: Fluxion::ShellKind::Bash,
          creates: existing)])

        run(step, runner).should be_a(Fluxion::StepResult::Skipped)
        runner.commands.should be_empty
      end
    end
  end

  describe "sudo" do
    it "hands the declared environment across sudo's reset" do
      # `sudo` discards the environment it was started with, so variables
      # given only to the process never reached the script.
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "s", script: "/tmp/s.sh", shell: Fluxion::ShellKind::Bash, sudo: true,
        environment: [Fluxion::ShellEnvironmentVariable.new("MODE", "fast"),
                      Fluxion::ShellEnvironmentVariable.new("NAME", "two words")])])

      executor = Fluxion::Executor::ShellScriptExecutor.new
      argv = executor.commands(step, executor.items(step).first).first.argv
      argv.should eq(["sudo", "env", "MODE=fast", "NAME=two words", "bash", "/tmp/s.sh"])
    end

    it "masks a sensitive value in the preview of that argv" do
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "s", script: "/tmp/s.sh", shell: Fluxion::ShellKind::Bash, sudo: true,
        environment: [Fluxion::ShellEnvironmentVariable.new("API_TOKEN", "hunter2seekrit", true)])])

      argv_for(step).join(' ').should_not contain("hunter2seekrit")
    end

    # As an argument the value was in the process list while the script ran,
    # and in sudo's log afterwards.
    it "hands a secret over in a file instead of putting its value in the argv" do
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "s", content: "echo hi\n", shell: Fluxion::ShellKind::Sh, sudo: true,
        environment: [Fluxion::ShellEnvironmentVariable.new("MODE", "fast"),
                      Fluxion::ShellEnvironmentVariable.new("API_TOKEN", "hunter2 'seekrit'", true)])])
      executor = Fluxion::Executor::ShellScriptExecutor.new
      hand_over = Fluxion::Executor::ShellItemSupport::SECRETS_HAND_OVER

      executor.commands(step, executor.items(step).first).first.argv.should eq(
        ["sudo", "sh", "-c", hand_over, "fluxion-env", "<secret environment>", "env", "MODE=fast", "sh", "<inline s>"])

      runner = SecretsReadingRunner.new
      run(step, runner).should be_a(Fluxion::StepResult::Success)

      argv = runner.argv.first
      argv.join(' ').should_not contain("hunter2")
      argv.first(5).should eq(["sudo", "sh", "-c", hand_over, "fluxion-env"])
      # Nothing root's shell is asked to start is left for PATH to decide.
      argv[6..8].should eq([Fluxion::Executor::Sudo.resolve("env"), "MODE=fast", Fluxion::Executor::Sudo.resolve("sh")])
      # What root's shell sources: quoted so the value is taken literally.
      runner.secrets.should eq("API_TOKEN='hunter2 '\\''seekrit'\\'''\n")
      runner.mode.should eq(0o600)
      # Gone with the command.
      File.exists?(argv[5]).should be_false
    end

    it "leaves an unprivileged script's environment out of its argv" do
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "s", script: "/tmp/s.sh", shell: Fluxion::ShellKind::Bash,
        environment: [Fluxion::ShellEnvironmentVariable.new("MODE", "fast")])])

      argv_for(step).should eq(["bash", "/tmp/s.sh"])
    end

    it "puts sudo ahead of the interpreter" do
      step = script_step([Fluxion::ShellScriptItem.new(
        name: "s", script: "/tmp/s.sh", shell: Fluxion::ShellKind::Bash, sudo: true)])

      argv_for(step).first(2).should eq(["sudo", "bash"])
    end
  end
end

describe "preview and run agree on the interpreter" do
  it "does not read a remote script's shebang" do
    # The bytes do not exist when `plan` runs, so reading them at execute time
    # would make the preview describe a different command than the run — the
    # one thing this codebase says it will not do.
    remote = Fluxion::ShellScriptItem.new(
      name: "vendor", url: "https://example.test/install.sh",
      sha256: Fluxion::Checksum.new(Fluxion::ChecksumAlgorithm::Sha256, "0" * 64))
    step = Fluxion::ShellScriptStep.new("setup", [remote])

    argv_for(step).first.should eq("/bin/bash")
  end

  it "uses a remote script's declared shell in the preview" do
    remote = Fluxion::ShellScriptItem.new(
      name: "vendor", url: "https://example.test/install.sh",
      shell: Fluxion::ShellKind::Sh,
      sha256: Fluxion::Checksum.new(Fluxion::ChecksumAlgorithm::Sha256, "0" * 64))
    step = Fluxion::ShellScriptStep.new("setup", [remote])

    argv_for(step).first.should eq("sh")
  end
end

# The remote path became reachable once `DownloadSupport` gave it an injectable
# transport; before that no spec could execute it without a network.
private class FakeFetchingScriptExecutor < Fluxion::Executor::ShellScriptExecutor
  def initialize(@transport : Fluxion::Executor::FakeHttpTransport)
    super()
  end

  protected def http_transport : Fluxion::Executor::HttpTransport
    @transport
  end
end

private def run_remote(step : Fluxion::ShellScriptStep,
                       transport : Fluxion::Executor::FakeHttpTransport,
                       runner = Fluxion::Executor::FakeShellRunner.new) : Fluxion::StepResult
  executor = FakeFetchingScriptExecutor.new(transport)
  executor.execute(step, executor.items(step).first, runner) { }
end

private def remote_step(body : String, digest : String,
                        shell : Fluxion::ShellKind? = nil) : Fluxion::ShellScriptStep
  Fluxion::ShellScriptStep.new("setup", [Fluxion::ShellScriptItem.new(
    name: "vendor", url: "https://example.test/install.sh", shell: shell,
    sha256: Fluxion::Checksum.new(Fluxion::ChecksumAlgorithm::Sha256, digest))])
end

describe "remote scripts" do
  it "downloads, verifies, and runs the fetched file" do
    body = "#!/bin/sh\necho hi\n"
    transport = Fluxion::Executor::FakeHttpTransport.new.on("https://example.test/install.sh", body)
    runner = Fluxion::Executor::FakeShellRunner.new

    result = run_remote(remote_step(body, Digest::SHA256.hexdigest(body)), transport, runner)

    result.should be_a(Fluxion::StepResult::Success)
    runner.argv.first.last.should end_with(".sh")
  end

  it "refuses to run bytes whose digest does not match" do
    # The pin is the whole reason a remote script is allowed at all.
    transport = Fluxion::Executor::FakeHttpTransport.new
      .on("https://example.test/install.sh", "tampered")
    runner = Fluxion::Executor::FakeShellRunner.new

    result = run_remote(remote_step("expected", Digest::SHA256.hexdigest("expected")),
      transport, runner)

    result.should be_a(Fluxion::StepResult::Failure)
    message = result.as(Fluxion::StepResult::Failure).error_message
    # Both digests, labelled, and the command that re-pins: the message is
    # the user's whole next step.
    message.should contain("is not the one this profile pinned")
    message.should contain("pinned sha256: #{Digest::SHA256.hexdigest("expected")}")
    message.should contain("served sha256: #{Digest::SHA256.hexdigest("tampered")}")
    message.should contain("fluxion pin --write")
    runner.commands.should be_empty
  end

  it "reports an unreachable host as a failed item rather than raising" do
    result = run_remote(remote_step("x", Digest::SHA256.hexdigest("x")),
      Fluxion::Executor::FakeHttpTransport.new)

    result.should be_a(Fluxion::StepResult::Failure)
  end

  it "re-runs when the pin changes" do
    # The item key is the URL, so re-pinning to a new release would otherwise
    # leave the step looking unchanged.
    one = Fluxion::State::Fingerprint.of(Fluxion::Phase.new("p",
      [remote_step("a", Digest::SHA256.hexdigest("a"))] of Fluxion::Step))
    two = Fluxion::State::Fingerprint.of(Fluxion::Phase.new("p",
      [remote_step("b", Digest::SHA256.hexdigest("b"))] of Fluxion::Step))

    two.should_not eq(one)
  end
end

describe "failure paths" do
  it "reports a local script that is not there" do
    step = Fluxion::ShellScriptStep.new("setup",
      [Fluxion::ShellScriptItem.new(name: "s", script: "/nope/absent.sh")])
    result = run(step)

    result.should be_a(Fluxion::StepResult::Failure)
    result.as(Fluxion::StepResult::Failure).error_message.should contain("/nope/absent.sh")
  end

  it "reports a non-zero exit with the command that produced it" do
    runner = Fluxion::Executor::FakeShellRunner.new.default(Fluxion::ProcessResult.new(3, "boom"))
    step = script_step([Fluxion::ShellScriptItem.new(
      name: "s", content: "exit 3\n", shell: Fluxion::ShellKind::Bash)])

    result = run(step, runner)
    failure = result.as(Fluxion::StepResult::Failure)
    failure.exit_code.should eq(3)
    failure.error_message.should contain("exited 3")
  end

  it "honours allowedExitCodes" do
    runner = Fluxion::Executor::FakeShellRunner.new.default(Fluxion::ProcessResult.new(1, ""))
    step = script_step([Fluxion::ShellScriptItem.new(
      name: "s", content: "exit 1\n", shell: Fluxion::ShellKind::Bash,
      allowed_exit_codes: [0, 1])])

    run(step, runner).should be_a(Fluxion::StepResult::Success)
  end
end

describe "a failing script" do
  it "quotes the end of what it printed, not all of it" do
    # A build prints hundreds of lines before the one that says why it died.
    output = (1..500).map { |number| "progress #{number}" }.join('\n') + "\nerror: linker failed\n"
    runner = Fluxion::Executor::FakeShellRunner.new.default(Fluxion::ProcessResult.new(2, output))
    step = script_step([Fluxion::ShellScriptItem.new(
      name: "build", content: "make\n", shell: Fluxion::ShellKind::Bash)])

    message = run(step, runner).as(Fluxion::StepResult::Failure).error_message

    message.lines.last.should eq("error: linker failed")
    message.should contain("progress 500")
    message.should_not contain("progress 1\n")
    message.should contain("481 earlier omitted")
    message.lines.size.should be < 25
  end

  it "shows what was printed before a timeout as well as the timeout" do
    result = Fluxion::ProcessResult.new(124, "compiling…\n", "Process timed out after 00:00:03")
    runner = Fluxion::Executor::FakeShellRunner.new.default(result)
    step = script_step([Fluxion::ShellScriptItem.new(
      name: "build", content: "make\n", shell: Fluxion::ShellKind::Bash)])

    message = run(step, runner).as(Fluxion::StepResult::Failure).error_message

    message.should contain("timed out")
    message.should contain("compiling…")
  end
end

describe Fluxion::Executor::ShellCommandExecutor do
  it "hands a sudo command its environment through env" do
    item = Fluxion::ShellCommandItem.new(name: "c", argv: ["install", "-d", "/opt/x"], sudo: true,
      environment: [Fluxion::ShellEnvironmentVariable.new("MODE", "fast")])
    step = Fluxion::ShellCommandStep.new("cmds", [item])
    executor = Fluxion::Executor::ShellCommandExecutor.new

    executor.commands(step, executor.items(step).first).first.argv
      .should eq(["sudo", "env", "MODE=fast", "install", "-d", "/opt/x"])
  end

  it "keeps the plain sudo form when there is nothing to hand over" do
    item = Fluxion::ShellCommandItem.new(name: "c", argv: ["install", "-d", "/opt/x"], sudo: true)
    step = Fluxion::ShellCommandStep.new("cmds", [item])
    executor = Fluxion::Executor::ShellCommandExecutor.new

    executor.commands(step, executor.items(step).first).first.argv
      .should eq(["sudo", "install", "-d", "/opt/x"])
  end
end
