require "../spec_helper"

# The convergence contract of `Orchestrator`: what a run asks before it runs an
# item, and what it remembers afterwards. Kept apart from orchestrator_spec.cr,
# which is about ordering, failure and cancellation.

private def packages(name : String, *names : String)
  Fluxion::PackagesStep.new(name, Fluxion::PackageManager::Dnf, names.to_a, continue_on_error: true)
end

private def commands(name : String, *lines : String, probe : String? = nil)
  items = lines.map { |line| Fluxion::ShellCommandItem.new(line, line) }.to_a
  Fluxion::ShellCommandStep.new(name, items, continue_on_error: true, probe_command: probe)
end

private def profile(*steps : Fluxion::Step)
  phase = Fluxion::Phase.new("base", steps.to_a.map(&.as(Fluxion::Step)))
  Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Fedora), [phase])
end

private def options(mode : Fluxion::Executor::RunMode = Fluxion::Executor::RunMode::Converge,
                    dry_run : Bool = false, only_phases : Array(String) = [] of String)
  Fluxion::Executor::RunOptions.new(mode: mode, dry_run: dry_run, only_phases: only_phases)
end

private def run(subject : Fluxion::Profile, runner : Fluxion::Executor::FakeShellRunner,
                store : Fluxion::State::Store? = nil,
                options : Fluxion::Executor::RunOptions = options())
  listener = Fluxion::RecordingExecutionListener.new
  orchestrator = Fluxion::Executor::Orchestrator.new(runner, state: store, host: Fluxion::HostFacts.new)
  {orchestrator.run(subject, options, listener), listener}
end

private def with_store(& : Fluxion::State::Store ->)
  directory = File.tempname("fluxion-state")
  begin
    yield Fluxion::State::Store.new(directory)
  ensure
    FileUtils.rm_rf(directory)
  end
end

# A host where `rpm -q` answers: installed, except for the packages named.
private def host(absent : Array(String) = [] of String) : Fluxion::Executor::FakeShellRunner
  runner = Fluxion::Executor::FakeShellRunner.new.available("rpm")
  absent.each { |name| runner.on("rpm -q #{name}", 1) }
  runner
end

# Looks at the state file from inside a run, the way a `kill -9` would find it.
private class StateWatchingRunner < Fluxion::Executor::FakeShellRunner
  getter seen = [] of Array(String)

  def initialize(@store : Fluxion::State::Store)
    super()
  end

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    @seen << (@store.exists?("default") ? @store.load("default").items.map(&.item_key) : [] of String)
    super(command, &sink)
  end
end

# Puts a tool on PATH once the command that installs it has run.
private class InstallingRunner < Fluxion::Executor::FakeShellRunner
  def initialize(@trigger : String, @provides : String)
    super()
  end

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    result = super(command, &sink)
    available(@provides) if command.argv.join(' ').includes?(@trigger)
    result
  end
end

describe "Fluxion::Executor::Orchestrator convergence" do
  describe "by default" do
    it "skips what the host already has, with no state at all" do
      runner = host(["curl"])
      summary, _ = run(profile(packages("tools", "git", "curl")), runner)

      runner.ran?("install -y git").should be_false
      runner.ran?("install -y curl").should be_true
      summary.succeeded.should eq(1)
      summary.skipped.should eq(1)
    end

    it "believes the host over state: a package removed after the run is installed again" do
      # State trusted first is how `pacman -Rns foo` followed by an apply
      # printed [DONE] and left foo missing.
      with_store do |store|
        subject = profile(packages("tools", "git"))
        run(subject, host(["git"]), store)
        store.load("default").items.map(&.item_key).should eq(["git"])

        removed = host(["git"])
        summary, _ = run(subject, removed, store)

        removed.ran?("install -y git").should be_true
        summary.succeeded.should eq(1)
      end
    end

    it "runs an item nothing can probe once, then skips it on state" do
      with_store do |store|
        subject = profile(commands("setup", "echo once >> log"))
        first = Fluxion::Executor::FakeShellRunner.new
        run(subject, first, store)
        first.ran?("echo once >> log").should be_true

        second = Fluxion::Executor::FakeShellRunner.new
        summary, listener = run(subject, second, store)

        second.commands.should be_empty
        summary.skipped.should eq(1)
        listener.results.first.as(Fluxion::StepResult::Skipped).reason.should start_with("already applied (recorded ")
      end
    end

    it "runs an item whose probe could not answer, whatever state remembers" do
      # No `rpm` to ask. A record of an earlier success is not evidence about
      # a host that cannot be looked at, and a package install is safe to
      # repeat; skipping here is how a tool that went missing stayed missing.
      with_store do |store|
        subject = profile(packages("tools", "git"))
        run(subject, Fluxion::Executor::FakeShellRunner.new, store)
        store.load("default").items.map(&.item_key).should eq(["git"])

        blind = Fluxion::Executor::FakeShellRunner.new
        summary, _ = run(subject, blind, store)

        blind.ran?("install -y git").should be_true
        summary.skipped.should eq(0)
      end
    end

    it "runs it again once the command behind the same name changes" do
      with_store do |store|
        before = Fluxion::ShellCommandStep.new("setup",
          [Fluxion::ShellCommandItem.new("configure", "echo one")], continue_on_error: true)
        after = Fluxion::ShellCommandStep.new("setup",
          [Fluxion::ShellCommandItem.new("configure", "echo two")], continue_on_error: true)
        run(profile(before), Fluxion::Executor::FakeShellRunner.new, store)

        second = Fluxion::Executor::FakeShellRunner.new
        run(profile(after), second, store)

        second.ran?("echo two").should be_true
      end
    end

    # One digest for the whole step used to sit beside every item's record,
    # so editing `second` ran `first` again — and `first` may append a line
    # to ~/.profile.
    it "runs only the command that changed, not the one-offs recorded beside it" do
      step = ->(second : String) do
        Fluxion::ShellCommandStep.new("setup", [
          Fluxion::ShellCommandItem.new("first", "echo first"),
          Fluxion::ShellCommandItem.new("second", second),
        ])
      end
      with_store do |store|
        run(profile(step.call("echo second")), Fluxion::Executor::FakeShellRunner.new, store)
        again = Fluxion::Executor::FakeShellRunner.new

        run(profile(step.call("echo second, edited")), again, store)

        again.ran?("echo second, edited").should be_true
        again.ran?("echo first").should be_false
      end
    end

    it "keeps a record written when the whole step shared one digest" do
      step = Fluxion::ShellCommandStep.new("setup", [
        Fluxion::ShellCommandItem.new("first", "echo first"),
        Fluxion::ShellCommandItem.new("second", "echo second"),
      ])
      with_store do |store|
        document = store.load("default")
        %w[first second].each do |key|
          document.record(Fluxion::State::ItemRecord.new("default", "setup", key, "shell_command", Time.utc,
            checksum: step.former_digest))
        end
        store.save(document)
        runner = Fluxion::Executor::FakeShellRunner.new

        run(profile(step), runner, store)

        runner.argv.should be_empty
        # Re-stamped, so the next edit to one is not read as a change to both.
        store.load("default").items.map(&.checksum).should eq(%w[first second].map { |key| step.item_digest(key) })
      end
    end

    it "runs a local script again when the file, its arguments or its environment change" do
      directory = File.tempname("fluxion-script")
      Dir.mkdir_p(directory)
      path = File.join(directory, "setup.sh")
      File.write(path, "echo one\n")
      script = ->(arguments : Array(String), token : String) do
        Fluxion::ShellScriptStep.new("scripts", [Fluxion::ShellScriptItem.new("setup", script: path, args: arguments,
          environment: [Fluxion::ShellEnvironmentVariable.new("TOKEN", token)])])
      end
      begin
        unchanged = script.call(["a"], "t").item_digest("setup")
        script.call(["a"], "t").item_digest("setup").should eq(unchanged)
        script.call(["b"], "t").item_digest("setup").should_not eq(unchanged)
        script.call(["a"], "u").item_digest("setup").should_not eq(unchanged)

        File.write(path, "echo two\n")
        script.call(["a"], "t").item_digest("setup").should_not eq(unchanged)
        File.delete(path)
        script.call(["a"], "t").item_digest("setup").should_not be_nil
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    # No probe for pipx, uv, npm or go: the record was the whole answer, and
    # the pin was in nothing the record was held against.
    it "installs a tool again when its version pin moves" do
      tool = ->(version : String) do
        Fluxion::ToolPackagesStep.new("py", Fluxion::ToolBackend::Pipx, [Fluxion::ToolPackage.new("cowsay", version)])
      end
      with_store do |store|
        run(profile(tool.call("5.0")), Fluxion::Executor::FakeShellRunner.new.available("pipx"), store)
        same = Fluxion::Executor::FakeShellRunner.new.available("pipx")
        run(profile(tool.call("5.0")), same, store)
        moved = Fluxion::Executor::FakeShellRunner.new.available("pipx")

        run(profile(tool.call("6.0")), moved, store)

        same.ran?("pipx install").should be_false
        moved.argv.should eq([["pipx", "install", "--force", "cowsay==6.0"]])
      end
    end

    it "lets a probeCommand decide, whatever state says" do
      with_store do |store|
        subject = profile(commands("setup", "make-thing", probe: "test -e /thing"))
        run(subject, Fluxion::Executor::FakeShellRunner.new.on("test -e /thing", 1), store)

        # Recorded as done, and gone from the host since.
        gone = Fluxion::Executor::FakeShellRunner.new.on("test -e /thing", 1)
        run(subject, gone, store)

        gone.ran?("make-thing").should be_true
      end
    end

    it "previews the same decisions without recording any of them" do
      with_store do |store|
        runner = host(["curl"])
        summary, _ = run(profile(packages("tools", "git", "curl")), runner, store, options(dry_run: true))

        summary.skipped.should eq(1)
        summary.dry_run.should eq(1)
        runner.ran?("install").should be_false
        store.exists?("default").should be_false
      end
    end
  end

  describe "--force" do
    it "runs everything, asking neither the host nor state" do
      with_store do |store|
        subject = profile(packages("tools", "git"), commands("setup", "echo once"))
        run(subject, host, store, options(Fluxion::Executor::RunMode::Force))

        again = host
        summary, _ = run(subject, again, store, options(Fluxion::Executor::RunMode::Force))

        again.ran?("rpm -q").should be_false
        again.ran?("install -y git").should be_true
        again.ran?("echo once").should be_true
        summary.succeeded.should eq(2)
      end
    end
  end

  describe "--re-probe" do
    it "ignores state, so an item with no probe runs again" do
      with_store do |store|
        subject = profile(commands("setup", "echo once"))
        run(subject, Fluxion::Executor::FakeShellRunner.new, store)

        again = Fluxion::Executor::FakeShellRunner.new
        run(subject, again, store, options(Fluxion::Executor::RunMode::LiveReprobe))

        again.ran?("echo once").should be_true
      end
    end
  end

  describe "work that is never finished" do
    it "runs a system update on every apply and never records it" do
      with_store do |store|
        update = Fluxion::SystemUpdateStep.new("upgrade", Fluxion::PackageManager::Pacman)
        run(profile(update), Fluxion::Executor::FakeShellRunner.new, store)

        again = Fluxion::Executor::FakeShellRunner.new
        summary, _ = run(profile(update), again, store)

        again.commands.should_not be_empty
        summary.succeeded.should eq(1)
        store.load("default").items.should be_empty
      end
    end

    it "asks a system update's probeCommand when the profile gives one" do
      update = Fluxion::SystemUpdateStep.new("upgrade", Fluxion::PackageManager::Pacman,
        probe_command: "test -z \"$(checkupdates)\"")
      runner = Fluxion::Executor::FakeShellRunner.new
      summary, _ = run(profile(update), runner)

      summary.skipped.should eq(1)
      runner.ran?("pacman -Syu").should be_false
    end
  end

  describe "a pre-install action" do
    upgrading = ->(names : Array(String)) do
      Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Dnf, names,
        actions: [Fluxion::PackageAction.new("upgrade")], continue_on_error: true)
    end

    it "runs when a package of its step is going to be installed" do
      runner = host(["curl"])
      run(profile(upgrading.call(["git", "curl"])), runner)

      runner.ran?("dnf upgrade").should be_true
      runner.ran?("install -y curl").should be_true
    end

    it "does not run when every package is already there" do
      runner = host
      summary, listener = run(profile(upgrading.call(["git", "curl"])), runner)

      runner.ran?("dnf upgrade").should be_false
      summary.succeeded.should eq(0)
      listener.results.first.as(Fluxion::StepResult::Skipped).reason.should eq("nothing to install")
    end

    it "is not remembered: a package added later gets a fresh one" do
      # Recorded as done, the action was skipped for ever, and the new package
      # was installed against a package database as old as the first apply.
      with_store do |store|
        run(profile(upgrading.call(["git"])), host(["git"]), store)
        store.load("default").items.map(&.item_key).should eq(["git"])

        later = host(["curl"])
        run(profile(upgrading.call(["git", "curl"])), later, store)

        later.ran?("dnf upgrade").should be_true
      end
    end
  end

  describe "state" do
    it "is on disk as each item finishes, not when the run ends" do
      # Written once at the end, a second Ctrl-C, a SIGKILL or a power cut
      # forty minutes into a bootstrap lost every record of it.
      with_store do |store|
        runner = StateWatchingRunner.new(store)
        run(profile(commands("setup", "first", "second", "third")), runner, store)

        runner.seen.should eq([[] of String, ["first"], ["first", "second"]])
      end
    end

    it "refuses a live run when the state file cannot be read, before running anything" do
      with_store do |store|
        Dir.mkdir_p(store.root)
        File.write(store.path("default"), "{ not json", perm: 0o600)
        runner = Fluxion::Executor::FakeShellRunner.new

        error = expect_raises(Fluxion::ExecutionError, /Failed to read state file/) do
          run(profile(commands("setup", "echo once")), runner, store)
        end
        error.message.to_s.should contain("fluxion state reset default --force")
        runner.commands.should be_empty
      end
    end

    it "previews without an unreadable state file, and says so" do
      with_store do |store|
        Dir.mkdir_p(store.root)
        File.write(store.path("default"), "{ not json", perm: 0o600)

        summary, _ = run(profile(commands("setup", "echo once")),
          Fluxion::Executor::FakeShellRunner.new, store, options(dry_run: true))

        summary.dry_run.should eq(1)
        summary.warnings.join.should contain("Failed to read state file")
      end
    end

    it "says when it could not be written, instead of finishing green and silent" do
      directory = File.tempname("fluxion-state")
      # A file where the state directory should be: nothing can be saved.
      File.write(directory, "")
      begin
        summary, _ = run(profile(commands("setup", "echo once")),
          Fluxion::Executor::FakeShellRunner.new, Fluxion::State::Store.new(directory))

        summary.succeeded.should eq(1)
        summary.ok?.should be_true
        summary.warnings.size.should eq(1)
        summary.warnings.first.should contain("State was not saved")
      ensure
        File.delete(directory)
      end
    end

    it "keeps a pending resume point through a run restricted with --phase" do
      with_store do |store|
        store.update("default", &.next_phase=("later"))
        run(profile(commands("setup", "echo once")), Fluxion::Executor::FakeShellRunner.new, store,
          options(only_phases: ["base"]))

        store.load("default").next_phase.should eq("later")
      end
    end
  end

  describe "a `when` guard on a command" do
    guarded = ->(name : String, command : String) do
      step = Fluxion::ShellCommandStep.new(name,
        [Fluxion::ShellCommandItem.new(command, command)], continue_on_error: true)
      step.condition = Fluxion::Condition.new(required_commands: ["jq"])
      step
    end

    it "is asked when the step is reached, so it sees a tool the run just installed" do
      # Asked once when the profile was loaded, the guard was unmet on a fresh
      # machine and the step was dropped — and ran only on a second apply.
      runner = InstallingRunner.new("install -y jq", "jq")
      summary, _ = run(profile(packages("tools", "jq"), guarded.call("uses-jq", "jq --version")), runner)

      runner.ran?("jq --version").should be_true
      summary.skipped.should eq(0)
    end

    it "skips the step, with the reason, when the tool is still missing" do
      runner = Fluxion::Executor::FakeShellRunner.new
      summary, listener = run(profile(guarded.call("uses-jq", "jq --version")), runner)

      runner.commands.should be_empty
      summary.skipped.should eq(1)
      summary.ok?.should be_true
      skipped = listener.results.first.as(Fluxion::StepResult::Skipped)
      skipped.reason.should eq("when.jq is not on PATH")
      # Left out, which is not the same as found in place.
      skipped.in_place?.should be_false
    end

    it "skips a whole phase the same way, without blocking what depends on it" do
      guard = Fluxion::Condition.new(any_commands: ["flatpak"])
      apps = Fluxion::Phase.new("apps", [commands("install-apps", "flatpak install x")] of Fluxion::Step, condition: guard)
      after = Fluxion::Phase.new("after", [commands("finish", "echo done")] of Fluxion::Step, depends_on: ["apps"])
      subject = Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Fedora), [apps, after])
      runner = Fluxion::Executor::FakeShellRunner.new

      summary, _ = run(subject, runner)

      runner.ran?("flatpak install x").should be_false
      runner.ran?("echo done").should be_true
      summary.blocked_phases.should be_empty
    end
  end

  it "rejects a phase selector that names no phase as its own kind of error" do
    expect_raises(Fluxion::Executor::Orchestrator::UnknownPhaseError, /Unknown phase: nope/) do
      run(profile(commands("setup", "echo once")), Fluxion::Executor::FakeShellRunner.new,
        options: options(only_phases: ["nope"]))
    end
  end
end
