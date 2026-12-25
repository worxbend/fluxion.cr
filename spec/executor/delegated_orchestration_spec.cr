require "../spec_helper"

# How a run treats a delegated step: what a dry run shows for it, and when a
# probe that says "installed" is not allowed to skip it.

private def with_workspace(& : String ->) : Nil
  directory = File.tempname("fluxion-delegated-orchestration-spec")
  Dir.mkdir_p(directory)
  begin
    yield directory
  ensure
    FileUtils.rm_rf(directory) rescue nil
  end
end

private def dotfiles_profile(configs : Array(String)) : Fluxion::Profile
  step = Fluxion::DotbotStep.new("dots", configs)
  phase = Fluxion::Phase.new("dotfiles", [step] of Fluxion::Step)
  Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Arch), [phase])
end

private def run(profile : Fluxion::Profile, runner : Fluxion::Executor::FakeShellRunner,
                options : Fluxion::Executor::RunOptions = Fluxion::Executor::RunOptions.new,
                store : Fluxion::State::Store? = nil)
  listener = Fluxion::RecordingExecutionListener.new
  summary = Fluxion::Executor::Orchestrator.new(runner, state: store)
    .run(profile, options, listener, Fluxion::CancellationSignal.new)
  {summary, listener}
end

describe Fluxion::Executor::Orchestrator do
  describe "a dry run of a delegated step" do
    it "passes the tool's own plan on to the listener" do
      with_workspace do |directory|
        config = File.join(directory, "install.conf.yaml")
        File.write(config, "- link: {}\n")
        runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")
          # The probe's question, answered "there is work to do": a preview
          # asks the host first, like the apply it describes, and an item
          # already in place is skipped without one.
          .on("--except shell", 0, "step  Would remove ~/.zshrc\n")
        runner.output["--dry-run"] = ["step  Would remove ~/.zshrc"]

        summary, listener = run(dotfiles_profile([config]), runner,
          Fluxion::Executor::RunOptions.new(dry_run: true))

        summary.dry_run.should eq(1)
        listener.events.compact_map(&.output_line).should eq(["step  Would remove ~/.zshrc"])
        # The probe and the dry run, nothing else: no apply reached the runner.
        runner.argv.should eq([
          ["/usr/bin/dotbot", "--config-file", config, "--dry-run", "--except", "shell"],
          ["/usr/bin/dotbot", "--config-file", config, "--dry-run"],
        ])
      end
    end

    it "counts a plan the tool refuses as a failed item" do
      with_workspace do |directory|
        config = File.join(directory, "install.conf.yaml")
        File.write(config, "- link: {}\n")
        runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")
          .on("--dry-run", 1, "error Some links were not successfully set up\n")

        summary, _ = run(dotfiles_profile([config]), runner,
          Fluxion::Executor::RunOptions.new(dry_run: true))

        summary.failed.should eq(1)
        summary.dry_run.should eq(0)
      end
    end
  end

  describe "a delegated step whose config changed since it was applied" do
    it "runs again even though the probe finds the old result in place" do
      # A probe sees that links and binaries exist, not which version of the
      # config put them there. An edited `shell:` directive, or a bumped
      # version in a binstaller profile, leaves every probe satisfied.
      with_workspace do |directory|
        config = File.join(directory, "install.conf.yaml")
        File.write(config, "- shell: [echo one]\n")
        store = Fluxion::State::Store.new(File.join(directory, "state"))
        converged = Fluxion::Executor::FakeShellRunner.new.available("dotbot")
        reprobe = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::LiveReprobe)

        run(dotfiles_profile([config]), converged, store: store)
        converged.commands.clear

        # Unchanged: the probe's "nothing to do" skips it.
        summary, _ = run(dotfiles_profile([config]), converged, reprobe, store)
        summary.skipped.should eq(1)
        converged.argv.should eq([["/usr/bin/dotbot", "--config-file", config, "--dry-run", "--except", "shell"]])
        converged.commands.clear

        File.write(config, "- shell: [echo two]\n")
        summary, _ = run(dotfiles_profile([config]), converged, reprobe, store)

        summary.succeeded.should eq(1)
        converged.argv.should eq([["/usr/bin/dotbot", "--config-file", config]])
      end
    end

    it "still skips a step that was never recorded when the probe finds it done" do
      # A machine set up by hand, or by the scripts Fluxion replaces: the host
      # already is what the profile asks for.
      with_workspace do |directory|
        config = File.join(directory, "install.conf.yaml")
        File.write(config, "- link: {}\n")
        store = Fluxion::State::Store.new(File.join(directory, "state"))
        runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")

        summary, _ = run(dotfiles_profile([config]), runner,
          Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::LiveReprobe), store)

        summary.skipped.should eq(1)
      end
    end

    it "notices the first edit to a config it only ever found already applied" do
      # Nothing ran on the first apply, so nothing used to be recorded, and
      # the edit below had no record to differ from: the probe, still
      # satisfied by what the old config left, skipped it for good.
      with_workspace do |directory|
        config = File.join(directory, "install.conf.yaml")
        File.write(config, "- shell: [echo one]\n")
        store = Fluxion::State::Store.new(File.join(directory, "state"))
        runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")
        reprobe = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::LiveReprobe)

        summary, _ = run(dotfiles_profile([config]), runner, reprobe, store)
        summary.skipped.should eq(1)
        runner.commands.clear

        File.write(config, "- shell: [echo two]\n")
        summary, _ = run(dotfiles_profile([config]), runner, reprobe, store)

        summary.succeeded.should eq(1)
        runner.argv.should eq([["/usr/bin/dotbot", "--config-file", config]])
      end
    end

    it "records nothing for a step found applied during a dry run" do
      with_workspace do |directory|
        config = File.join(directory, "install.conf.yaml")
        File.write(config, "- link: {}\n")
        store = Fluxion::State::Store.new(File.join(directory, "state"))
        runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")

        run(dotfiles_profile([config]), runner,
          Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::LiveReprobe, dry_run: true), store)

        Dir.exists?(File.join(directory, "state")).should be_false
      end
    end
  end
end
