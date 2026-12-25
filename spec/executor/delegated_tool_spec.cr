require "../spec_helper"

# What the three delegated executors share: how a dry run gets the tool's own
# plan, what a failure says, and which copy of the tool runs.

private def with_config(name : String = "install.conf.yaml", & : String ->) : Nil
  directory = File.tempname("fluxion-delegated-tool-spec")
  Dir.mkdir_p(directory)
  path = File.join(directory, name)
  File.write(path, "- link: {}\n")
  begin
    yield path
  ensure
    FileUtils.rm_rf(directory) rescue nil
  end
end

private def collect(& : Proc(String, Nil) -> Fluxion::StepResult) : {Fluxion::StepResult, Array(String)}
  lines = [] of String
  result = yield ->(line : String) { lines << line; nil }
  {result, lines}
end

# The real broker in front of a transport that refuses everything, standing in
# for a machine that cannot reach GitHub.
private class UnreachableBroker < Fluxion::Executor::ToolBroker
  protected def http_transport : Fluxion::Executor::HttpTransport
    Fluxion::Executor::FakeHttpTransport.new
  end
end

private class OfflineDotbotExecutor < Fluxion::Executor::DotbotExecutor
  protected def broker(runner : Fluxion::Executor::ShellRunner) : Fluxion::Executor::ToolBroker
    UnreachableBroker.new(runner)
  end
end

private def with_empty_cache(&) : Nil
  cache = File.tempname("fluxion-delegated-tool-cache")
  previous = ENV["XDG_CACHE_HOME"]?
  ENV["XDG_CACHE_HOME"] = cache
  begin
    yield
  ensure
    previous ? (ENV["XDG_CACHE_HOME"] = previous) : ENV.delete("XDG_CACHE_HOME")
    FileUtils.rm_rf(cache) rescue nil
  end
end

describe Fluxion::Executor::DelegatedToolExecutor do
  describe "#preview with a runner" do
    it "runs the tool's own dry run and streams what it prints" do
      with_config do |config|
        step = Fluxion::DotbotStep.new("dots", config)
        executor = Fluxion::Executor::DotbotExecutor.new
        runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")
        runner.output["--dry-run"] = ["step  Would remove ~/.zshrc"]

        result, lines = collect do |sink|
          executor.preview(step, executor.items(step).first, runner) { |line| sink.call(line) }
        end

        result.as(Fluxion::StepResult::DryRun).would_execute.should eq(["dotbot", "--config-file", config, "--dry-run"])
        lines.should eq(["step  Would remove ~/.zshrc"])
        runner.argv.should eq([["/usr/bin/dotbot", "--config-file", config, "--dry-run"]])
      end
    end

    it "never runs binstaller's apply" do
      with_config("binstaller.yaml") do |config|
        step = Fluxion::BinstallerProfileStep.new("binaries", config)
        executor = Fluxion::Executor::BinstallerExecutor.new
        runner = Fluxion::Executor::FakeShellRunner.new.available("binstaller")

        executor.preview(step, executor.items(step).first, runner) { }

        runner.argv.should eq([["/usr/bin/binstaller", "plan", "--config", config]])
      end
    end

    it "fails the item when the tool refuses its own plan" do
      # The same config is about to be handed to the same tool for real.
      with_config("binstaller.yaml") do |config|
        step = Fluxion::BinstallerProfileStep.new("binaries", config, only: ["nope"])
        executor = Fluxion::Executor::BinstallerExecutor.new
        runner = Fluxion::Executor::FakeShellRunner.new.available("binstaller")
          .on("plan", 1, "selection: unknown tool 'nope'\n")

        result = executor.preview(step, executor.items(step).first, runner) { }

        failure = result.as(Fluxion::StepResult::Failure)
        failure.error_message.should contain("rejected its own plan")
        failure.error_message.should contain("unknown tool 'nope'")
      end
    end

    it "fails the item when the config is not there" do
      step = Fluxion::NerdFontsStep.new("fonts", "/nope/absent.yaml")
      executor = Fluxion::Executor::NerdFontsExecutor.new
      runner = Fluxion::Executor::FakeShellRunner.new.available("nerd-fonts-installer")

      result = executor.preview(step, executor.items(step).first, runner) { }

      result.as(Fluxion::StepResult::Failure).error_message.should contain("/nope/absent.yaml")
      runner.commands.should be_empty
    end

    it "falls back to the command line, and says why, when the tool cannot be fetched" do
      # Being offline says nothing about the config, so it is not a failure.
      with_config do |config|
        with_empty_cache do
          step = Fluxion::DotbotStep.new("dots", config)
          executor = OfflineDotbotExecutor.new

          result, lines = collect do |sink|
            executor.preview(step, executor.items(step).first, Fluxion::Executor::FakeShellRunner.new) { |line| sink.call(line) }
          end

          result.should be_a(Fluxion::StepResult::DryRun)
          lines.size.should eq(1)
          lines.first.should start_with("no preview from dotbot: ")
        end
      end
    end
  end

  describe "#execute" do
    it "says so when it runs a copy from PATH instead of the pinned release" do
      with_config do |config|
        step = Fluxion::DotbotStep.new("dots", config)
        executor = Fluxion::Executor::DotbotExecutor.new
        runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")

        result, lines = collect do |sink|
          executor.execute(step, executor.items(step).first, runner) { |line| sink.call(line) }
        end

        result.should be_a(Fluxion::StepResult::Success)
        lines.should eq(["using /usr/bin/dotbot from PATH instead of the pinned dotbot #{Fluxion::DotbotStep::DEFAULT_INSTALLER_VERSION}"])
      end
    end

    it "runs one invocation per config of a list, each against its own file" do
      with_config do |shared|
        overlay = File.join(File.dirname(shared), "arch.conf.yaml")
        File.write(overlay, "- link: {}\n")
        step = Fluxion::DotbotStep.new("dots", [shared, overlay])
        executor = Fluxion::Executor::DotbotExecutor.new
        runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")

        executor.items(step).each { |item| executor.execute(step, item, runner) { } }

        runner.argv.should eq([
          ["/usr/bin/dotbot", "--config-file", shared],
          ["/usr/bin/dotbot", "--config-file", overlay],
        ])
      end
    end

    it "quotes the end of the tool's output in a failure, not all of it" do
      # binstaller prints a download line per tool before the one that says
      # what went wrong; as a failure message the whole log buried it.
      with_config("binstaller.yaml") do |config|
        step = Fluxion::BinstallerProfileStep.new("binaries", config)
        executor = Fluxion::Executor::BinstallerExecutor.new
        noise = (1..40).map { |index| "completed tool-#{index}" }.join('\n')
        runner = Fluxion::Executor::FakeShellRunner.new.available("binstaller")
          .on("apply", 1, "#{noise}\nfailed neovim: sudo credentials unavailable\n")

        result = executor.execute(step, executor.items(step).first, runner) { }

        message = result.as(Fluxion::StepResult::Failure).error_message
        # The command as it was run, so it can be pasted and run again.
        message.should start_with("/usr/bin/binstaller apply --config #{config} exited 1: ")
        message.should contain("failed neovim: sudo credentials unavailable")
        message.should_not contain("completed tool-1\n")
        message.should contain("29 earlier omitted")
        message.lines.size.should be <= Fluxion::Executor::DelegatedToolExecutor::FAILURE_LINES + 1
      end
    end

    it "tells the user what to do when the tool cannot be downloaded" do
      with_config do |config|
        with_empty_cache do
          step = Fluxion::DotbotStep.new("dots", config)
          executor = OfflineDotbotExecutor.new

          result = executor.execute(step, executor.items(step).first, Fluxion::Executor::FakeShellRunner.new) { }

          message = result.as(Fluxion::StepResult::Failure).error_message
          message.should contain("failed to prepare dotbot")
          message.should contain("fluxion tools install dotbot")
          message.should contain("on PATH")
        end
      end
    end
  end
end

describe Fluxion::DotbotStep do
  it "is one item per config, in the order given" do
    step = Fluxion::DotbotStep.new("dots", ["/d/install.conf.yaml", "/d/arch/install.conf.yaml"])

    step.items.map(&.key).should eq(["/d/install.conf.yaml", "/d/arch/install.conf.yaml"])
    step.delegated_configs.should eq(["/d/install.conf.yaml", "/d/arch/install.conf.yaml"])
    step.config.should eq("/d/install.conf.yaml")
  end

  it "digests every config, so editing an overlay is a change" do
    with_config do |shared|
      overlay = File.join(File.dirname(shared), "arch.conf.yaml")
      File.write(overlay, "- link: {}\n")
      before = Fluxion::DotbotStep.new("dots", [shared, overlay]).content_digest

      File.write(overlay, "- link: {~/x: x}\n")

      Fluxion::DotbotStep.new("dots", [shared, overlay]).content_digest.should_not eq(before)
    end
  end

  it "digests the order, because a later config's links win" do
    with_config do |shared|
      overlay = File.join(File.dirname(shared), "arch.conf.yaml")
      File.write(overlay, "- link: {~/x: x}\n")

      Fluxion::DotbotStep.new("dots", [shared, overlay]).content_digest
        .should_not eq(Fluxion::DotbotStep.new("dots", [overlay, shared]).content_digest)
    end
  end

  it "digests a single config exactly as a one-entry list" do
    # State written before lists existed has to keep matching.
    with_config do |config|
      Fluxion::DotbotStep.new("dots", config).content_digest
        .should eq(Fluxion::DotbotStep.new("dots", [config]).content_digest)
    end
  end
end
