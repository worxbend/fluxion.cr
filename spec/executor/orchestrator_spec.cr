require "../spec_helper"

private def packages(name : String, *names : String, continue_on_error : Bool = true)
  Fluxion::PackagesStep.new(name, Fluxion::PackageManager::Dnf, names.to_a,
    continue_on_error: continue_on_error)
end

private def phase(name : String, steps : Array(Fluxion::Step),
                  depends_on : Array(String) = [] of String,
                  continue_on_step_error : Bool = true,
                  restart : Fluxion::RestartPolicy = Fluxion::RestartPolicy::None.new)
  Fluxion::Phase.new(name, steps, depends_on, restart, continue_on_step_error)
end

# The fingerprint of a phase holding one step, which is how the "editing this
# field has to be visible" cases below are stated.
private def fingerprint_of(step : Fluxion::Step) : String
  Fluxion::State::Fingerprint.of(phase("base", [step] of Fluxion::Step))
end

private def profile(phases : Array(Fluxion::Phase))
  Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Fedora), phases)
end

# Raises something outside the closed error set, standing in for a genuine bug
# escaping mid-run.
private class ExplodingRunner < Fluxion::Executor::FakeShellRunner
  def initialize(@trigger : String)
    super()
  end

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    raise "unexpected" if command.argv.join(' ').includes?(@trigger)
    super(command, &sink)
  end
end

# Trips the cancellation signal as soon as a matching command has run, standing
# in for Ctrl-C arriving while a step is part-way through its items.
private class CancellingRunner < Fluxion::Executor::FakeShellRunner
  def initialize(@trigger : String, @cancellation : Fluxion::CancellationSignal)
    super()
  end

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    result = super(command, &sink)
    @cancellation.cancel if command.argv.join(' ').includes?(@trigger)
    result
  end
end

private def run(subject : Fluxion::Profile,
                runner : Fluxion::Executor::FakeShellRunner = Fluxion::Executor::FakeShellRunner.new,
                options : Fluxion::Executor::RunOptions = Fluxion::Executor::RunOptions.new,
                store : Fluxion::State::Store? = nil,
                cancellation : Fluxion::CancellationSignal = Fluxion::CancellationSignal.new)
  listener = Fluxion::RecordingExecutionListener.new
  orchestrator = Fluxion::Executor::Orchestrator.new(runner, state: store)
  summary = orchestrator.run(subject, options, listener, cancellation)
  {summary, listener, runner}
end

# A step of a kind no executor is registered for, standing in for a profile
# built by a newer Fluxion than the one running it.
private class UnknownStep < Fluxion::Step
  def kind : String
    "invented"
  end

  def item_type : Fluxion::ItemType
    Fluxion::ItemType::Package
  end

  def items : Array(Fluxion::ItemRef)
    [Fluxion::ItemRef.new(@name, "package", @name)]
  end
end

# Answers a step's `probeCommand` the way a real host would after the step's
# first item has done its work: false until any other command has run, true
# from then on — a first script that creates what the probe tests for.
private class FirstItemSatisfiesProbe < Fluxion::Executor::FakeShellRunner
  PROBE = "test -f /tmp/fluxion-spec-marker"

  def initialize(@satisfied : Bool = false)
    super()
  end

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    result = super(command, &sink)
    return Fluxion::ProcessResult.new(@satisfied ? 0 : 1) if command.argv.join(' ').includes?(PROBE)

    @satisfied = true
    result
  end

  def probes : Int32
    argv.count(&.join(' ').includes?(PROBE))
  end
end

# A host that can be asked what it has: `rpm -q` finds every package but the
# ones named. A second run needs one, because a probe that cannot answer —
# the plain fake has no `rpm` — is no reason to leave an item alone.
private def host(absent : Array(String) = [] of String) : Fluxion::Executor::FakeShellRunner
  runner = Fluxion::Executor::FakeShellRunner.new.available("rpm")
  absent.each { |name| runner.on("rpm -q #{name}", 1) }
  runner
end

private def with_store(& : Fluxion::State::Store ->)
  directory = File.tempname("fluxion-state")
  begin
    yield Fluxion::State::Store.new(directory)
  ensure
    FileUtils.rm_rf(directory)
  end
end

describe Fluxion::Executor::Orchestrator do
  it "fails a step whose kind nothing can carry out" do
    summary, listener, _ = run(profile([phase("base", [UnknownStep.new("mystery")] of Fluxion::Step)]))

    summary.failed.should eq(1)
    summary.ok?.should be_false
    listener.results.first.as(Fluxion::StepResult::Failure)
      .error_message.should contain("no executor for step kind 'invented'")
  end

  it "does not run the steps behind a source setup whose kind has no executor" do
    # A source setup configures the repository the packages after it install
    # from, so an unusable one is not something to note and carry on past.
    subject = Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Fedora),
      [phase("base", [packages("tools", "git")] of Fluxion::Step)],
      source_setups: [Fluxion::SourceSetup.new(UnknownStep.new("repo"), Fluxion::PackageManager::Dnf)])

    summary, _, runner = run(subject)

    summary.ok?.should be_false
    runner.argv.should be_empty
  end

  it "runs every item of every step" do
    summary, _, runner = run(profile([phase("base", [packages("tools", "git", "curl")] of Fluxion::Step)]))

    summary.succeeded.should eq(2)
    summary.ok?.should be_true
    # One transaction for the list; see "package batching" below.
    runner.argv.should eq([["sudo", "dnf", "install", "-y", "git", "curl"]])
  end

  it "runs phases in dependency order" do
    subject = profile([
      phase("desktop", [packages("apps", "gnome")] of Fluxion::Step, depends_on: ["base"]),
      phase("base", [packages("tools", "git")] of Fluxion::Step),
    ])
    _, listener, _ = run(subject)

    phases = listener.events.select(&.kind.phase_started?).map(&.step_name)
    phases.should eq(%w[base desktop])
  end

  it "keeps installing the other packages after one fails" do
    # The isolation is the whole point of a package step: one bad name should
    # not lose the rest of the list. The name fails the batch as well as its
    # own install, as it would for a real package manager.
    runner = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
    summary, _, _ = run(profile([phase("base", [packages("tools", "git", "broken", "curl")] of Fluxion::Step)]),
      runner)

    summary.succeeded.should eq(2)
    summary.failed.should eq(1)
    runner.ran?("install -y curl").should be_true
  end

  it "stops a step at the first failure when continueOnError is off" do
    runner = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
    step = packages("tools", "broken", "curl", continue_on_error: false)
    _, _, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner)

    runner.ran?("install -y curl").should be_false
  end

  it "blocks a phase whose dependency failed, and says which" do
    runner = Fluxion::Executor::FakeShellRunner.new.on("install -y git", 1)
    subject = profile([
      phase("base", [packages("tools", "git", continue_on_error: false)] of Fluxion::Step,
        continue_on_step_error: false),
      phase("desktop", [packages("apps", "gnome")] of Fluxion::Step, depends_on: ["base"]),
    ])
    summary, listener, _ = run(subject, runner)

    summary.failed_phases.should eq(["base"])
    summary.blocked_phases.should eq(["desktop"])

    blocked = listener.events.find!(&.kind.phase_blocked?)
    blocked.step_name.should eq("desktop")
    blocked.item.should eq("base")
    runner.ran?("install -y gnome").should be_false
  end

  it "reports what a dry run would do without running anything" do
    options = Fluxion::Executor::RunOptions.new(dry_run: true)
    summary, listener, runner = run(profile([phase("base", [packages("tools", "git")] of Fluxion::Step)]),
      options: options)

    summary.dry_run.should eq(1)
    runner.commands.should be_empty

    preview = listener.results.compact_map(&.as?(Fluxion::StepResult::DryRun)).first
    preview.would_execute.should eq(["sudo", "dnf", "install", "-y", "git"])
  end

  it "halts at an interrupt and records where to resume" do
    subject = profile([
      phase("base", [
        packages("tools", "git"),
        Fluxion::InterruptStep.new("relogin", "Log out and back in."),
        packages("after", "vim"),
      ] of Fluxion::Step),
      phase("later", [packages("more", "curl")] of Fluxion::Step),
    ])
    summary, _, runner = run(subject)

    summary.paused.should eq(1)
    # The interrupted phase itself: it still has steps after the checkpoint.
    summary.next_phase.should eq("base")
    summary.resumable?.should be_true
    # The interrupt stops the run, so nothing after it may have started.
    runner.ran?("install -y vim").should be_false
    runner.ran?("install -y curl").should be_false
  end

  describe "an interrupt that already stopped a run" do
    # It used to stop every run. Nothing recorded that the checkpoint had been
    # reached, so the next apply halted at the same step again, with the same
    # exit 75, and the steps behind it could never run.
    it "is passed by the next run, which reaches the steps after it" do
      with_store do |store|
        subject = profile([
          phase("base", [
            packages("tools", "git"),
            Fluxion::InterruptStep.new("relogin", "Log out and back in."),
            packages("after", "vim"),
          ] of Fluxion::Step),
          phase("later", [packages("more", "curl")] of Fluxion::Step),
        ])
        run(subject, store: store)
        store.load("default").passed_checkpoints.should eq(["relogin"])

        summary, listener, second = run(subject, host(["vim", "curl"]), store: store)

        summary.paused.should eq(0)
        summary.next_phase.should be_nil
        second.ran?("install -y git").should be_false
        second.ran?("install -y vim").should be_true
        second.ran?("install -y curl").should be_true
        listener.results.compact_map(&.as?(Fluxion::StepResult::Skipped)).map(&.reason)
          .should contain("checkpoint already passed")
        store.load("default").next_phase.should be_nil
      end
    end

    it "is passed under --force too, or nothing behind it could be forced" do
      with_store do |store|
        subject = profile([phase("base", [
          Fluxion::InterruptStep.new("relogin", "Log out."),
          packages("after", "vim"),
        ] of Fluxion::Step)])
        run(subject, store: store)

        forcing = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Force)
        summary, _, second = run(subject, options: forcing, store: store)

        summary.paused.should eq(0)
        second.ran?("install -y vim").should be_true
      end
    end

    it "stops a run again once it is forgotten" do
      with_store do |store|
        subject = profile([phase("base", [Fluxion::InterruptStep.new("relogin", "Log out.")] of Fluxion::Step)])
        run(subject, store: store)
        store.update("default", &.forget_checkpoint("relogin"))

        summary, _, _ = run(subject, store: store)
        summary.paused.should eq(1)
      end
    end
  end

  it "does not stop at an interrupt when an earlier step of the phase failed" do
    # "Log out and carry on" is the wrong advice over a broken base, and a
    # checkpoint marked passed would let the next run sail by it.
    with_store do |store|
      failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
      subject = profile([phase("base", [
        packages("tools", "broken"),
        Fluxion::InterruptStep.new("relogin", "Log out."),
        packages("after", "vim"),
      ] of Fluxion::Step)])
      summary, _, runner = run(subject, failing, store: store)

      summary.paused.should eq(0)
      summary.failed_phases.should eq(["base"])
      runner.ran?("install -y vim").should be_false
      store.load("default").passed_checkpoints.should be_empty
    end
  end

  describe "what a failure stops" do
    it "lets dependents run after a failure in a step that tolerates them" do
      # One mistyped package name in `base` used to block every phase that
      # depended on it, though the list said `continueOnError: true`.
      failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
      subject = profile([
        phase("base", [packages("tools", "git", "broken")] of Fluxion::Step),
        phase("desktop", [packages("apps", "vim")] of Fluxion::Step, depends_on: ["base"]),
      ])
      summary, listener, runner = run(subject, failing)

      summary.failed.should eq(1)
      summary.ok?.should be_false
      summary.failed_phases.should be_empty
      summary.blocked_phases.should be_empty
      runner.ran?("install -y vim").should be_true
      listener.events.any?(&.kind.phase_failed?).should be_false
    end

    it "fails the phase and blocks dependents when a required step fails" do
      failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
      subject = profile([
        phase("base", [
          packages("tools", "broken", continue_on_error: false),
          packages("more", "git"),
        ] of Fluxion::Step),
        phase("desktop", [packages("apps", "vim")] of Fluxion::Step, depends_on: ["base"]),
      ])
      summary, _, runner = run(subject, failing)

      summary.failed_phases.should eq(["base"])
      summary.blocked_phases.should eq(["desktop"])
      # The phase did not ask to stop, so its other steps still ran.
      runner.ran?("install -y git").should be_true
      runner.ran?("install -y vim").should be_false
    end

    it "ends a strict phase at its first failure of any kind" do
      failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
      subject = profile([
        phase("base", [
          packages("tools", "broken"),
          packages("more", "git"),
        ] of Fluxion::Step, continue_on_step_error: false),
        phase("desktop", [packages("apps", "vim")] of Fluxion::Step, depends_on: ["base"]),
      ])
      summary, _, runner = run(subject, failing)

      summary.failed_phases.should eq(["base"])
      summary.blocked_phases.should eq(["desktop"])
      runner.ran?("install -y git").should be_false
    end

    it "still asks for the logout a phase with tolerated failures needs, without calling it completed" do
      with_store do |store|
        failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
        subject = profile([phase("session", [packages("tools", "zsh", "broken")] of Fluxion::Step,
          restart: Fluxion::RestartPolicy::PromptLogout.new("Log out."))])
        summary, _, _ = run(subject, failing, store: store)

        summary.logout_required?.should be_true
        summary.ok?.should be_false
        store.load("default")
          .phase_completed?("session", Fluxion::State::Fingerprint.of(subject.phases.first)).should be_false
      end
    end

    it "does not record a phase with tolerated failures as completed" do
      with_store do |store|
        failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
        subject = profile([phase("base", [packages("tools", "git", "broken")] of Fluxion::Step)])
        run(subject, failing, store: store)

        document = store.load("default")
        document.phase_completed?("base", Fluxion::State::Fingerprint.of(subject.phases.first)).should be_false
        document.items.map(&.item_key).should eq(["git"])
      end
    end
  end

  it "halts after a phase that requires a logout" do
    subject = profile([
      phase("shell", [packages("tools", "zsh")] of Fluxion::Step,
        restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run.")),
      phase("later", [packages("more", "curl")] of Fluxion::Step),
    ])
    _, listener, runner = run(subject)

    restart = listener.events.find!(&.kind.restart_required?)
    restart.item.should eq("Log out, then re-run.")
    runner.ran?("install -y curl").should be_false
  end

  it "reports a logout checkpoint on the summary" do
    subject = profile([
      phase("shell", [packages("tools", "zsh")] of Fluxion::Step,
        restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run.")),
      phase("later", [packages("more", "curl")] of Fluxion::Step),
    ])
    summary, _, _ = run(subject)

    summary.logout_required?.should be_true
    summary.next_phase.should eq("later")
  end

  it "records a phase that asked for a logout as completed, so the next run skips it" do
    directory = File.tempname("fluxion-state")
    store = Fluxion::State::Store.new(directory)

    begin
      subject = profile([
        phase("shell", [packages("tools", "zsh")] of Fluxion::Step,
          restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run.")),
        phase("later", [packages("more", "curl")] of Fluxion::Step),
      ])
      run(subject, store: store)

      document = store.load("default")
      document.phase_completed?("shell", Fluxion::State::Fingerprint.of(subject.phases.first)).should be_true
      document.next_phase.should eq("later")

      skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)
      summary, listener, second = run(subject, host(["curl"]), options: skipping, store: store)

      listener.events.any?(&.kind.restart_required?).should be_false
      summary.logout_required?.should be_false
      second.ran?("install -y zsh").should be_false
      second.ran?("install -y curl").should be_true
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  describe "a logout a stopped run still owes" do
    # A phase that added the user to a group and then failed on a later item
    # asked for nothing. Once that item was fixed by hand, the next run skipped
    # every item, so it asked for nothing either, though the group change still
    # needed a logout to take effect.
    it "is asked for by the run that completes the phase" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)
      logout = Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run.")

      begin
        failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
        first = profile([phase("session",
          [packages("groups", "zsh"),
           packages("extras", "broken", continue_on_error: false)] of Fluxion::Step, restart: logout)])
        summary, listener, _ = run(first, failing, store: store)

        summary.failed_phases.should eq(["session"])
        listener.events.any?(&.kind.restart_required?).should be_false
        store.load("default").pending_logout.should eq(["session"])

        # The user fixed the failing item by hand and dropped it.
        fixed = profile([phase("session", [packages("groups", "zsh")] of Fluxion::Step, restart: logout)])
        skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)
        summary, listener, second = run(fixed, host, options: skipping, store: store)

        second.ran?("install -y zsh").should be_false
        listener.events.any?(&.kind.restart_required?).should be_true
        summary.logout_required?.should be_true
        store.load("default").pending_logout.should be_empty

        # Asked once: the run after the logout finds the phase done.
        summary, listener, _ = run(fixed, host, options: skipping, store: store)
        listener.events.any?(&.kind.restart_required?).should be_false
        summary.logout_required?.should be_false
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "is owed by a phase the user cancelled after it changed the host" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        cancellation = Fluxion::CancellationSignal.new
        runner = CancellingRunner.new("install -y zsh", cancellation)
        subject = profile([phase("session",
          [packages("groups", "zsh"), packages("extras", "curl")] of Fluxion::Step,
          restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run."))])
        run(subject, runner, store: store, cancellation: cancellation)

        store.load("default").pending_logout.should eq(["session"])
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "is not owed by a phase that failed before changing anything" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
        subject = profile([phase("session", [packages("extras", "broken")] of Fluxion::Step,
          restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run."))])
        run(subject, failing, store: store)

        store.load("default").pending_logout.should be_empty
      ensure
        FileUtils.rm_rf(directory)
      end
    end
  end

  describe "a logout phase that ran nothing" do
    # A phase that ran nothing has nothing for the user to log out of, so it
    # neither asks nor stops the run; it is still recorded as completed.
    it "does not ask when a re-probe finds every item installed" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        runner = Fluxion::Executor::FakeShellRunner.new
          .available("dpkg-query")
          .on("\\n zsh", 0, "install ok installed|5.9-6\n")
        shell = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[zsh])
        subject = profile([
          phase("shell", [shell] of Fluxion::Step,
            restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run.")),
          phase("later", [packages("more", "curl")] of Fluxion::Step),
        ])
        reprobing = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::LiveReprobe)
        summary, listener, _ = run(subject, runner, options: reprobing, store: store)

        listener.events.any?(&.kind.restart_required?).should be_false
        summary.logout_required?.should be_false
        summary.skipped.should eq(1)
        runner.ran?("install -y zsh").should be_false
        runner.ran?("install -y curl").should be_true
        store.load("default")
          .phase_completed?("shell", Fluxion::State::Fingerprint.of(subject.phases.first)).should be_true
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "does not ask again when the phase holds an assert, which is never skipped whole" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        guard = Fluxion::AssertStep.new("zsh-guard", "command -v zsh", "zsh must be installed")
        subject = profile([
          phase("shell", [packages("tools", "zsh"), guard] of Fluxion::Step,
            restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run.")),
          phase("later", [packages("more", "curl")] of Fluxion::Step),
        ])
        first, _, _ = run(subject, store: store)
        first.logout_required?.should be_true

        skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)
        summary, listener, second = run(subject, host(["curl"]), options: skipping, store: store)

        second.ran?("command -v zsh").should be_true
        second.ran?("install -y zsh").should be_false
        listener.events.any?(&.kind.restart_required?).should be_false
        summary.logout_required?.should be_false
        second.ran?("install -y curl").should be_true
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "still asks in a preview when an item would run" do
      subject = profile([
        phase("shell", [packages("tools", "zsh")] of Fluxion::Step,
          restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run.")),
      ])
      previewing = Fluxion::Executor::RunOptions.new(dry_run: true)
      _, listener, _ = run(subject, options: previewing)

      listener.events.any?(&.kind.restart_required?).should be_true
    end
  end

  it "refuses to run an unknown phase rather than doing nothing quietly" do
    options = Fluxion::Executor::RunOptions.new(only_phases: ["nope"])
    expect_raises(Fluxion::ExecutionError, /Unknown phase: nope/) do
      run(profile([phase("base", [packages("tools", "git")] of Fluxion::Step)]), options: options)
    end
  end

  it "runs only the selected phase" do
    subject = profile([
      phase("base", [packages("tools", "git")] of Fluxion::Step),
      phase("desktop", [packages("apps", "gnome")] of Fluxion::Step),
    ])
    options = Fluxion::Executor::RunOptions.new(only_phases: ["desktop"])
    _, _, runner = run(subject, options: options)

    runner.ran?("install -y gnome").should be_true
    runner.ran?("install -y git").should be_false
  end

  it "resumes from a named phase" do
    subject = profile([
      phase("base", [packages("tools", "git")] of Fluxion::Step),
      phase("desktop", [packages("apps", "gnome")] of Fluxion::Step),
    ])
    options = Fluxion::Executor::RunOptions.new(from_phase: "desktop")
    _, _, runner = run(subject, options: options)

    runner.ran?("install -y git").should be_false
    runner.ran?("install -y gnome").should be_true
  end

  it "requires approval for a guarded item, without prompting" do
    # A run that waits for input is a run that hangs unattended, so a guarded
    # item fails rather than asking.
    guarded = Fluxion::ShellCommandStep.new("risky", [
      Fluxion::ShellCommandItem.new(name: "wipe", shell_command: "rm -rf /tmp/x", confirm: "confirm"),
    ])
    summary, _, runner = run(profile([phase("base", [guarded] of Fluxion::Step)]))

    summary.failed.should eq(1)
    runner.commands.should be_empty
  end

  it "runs a guarded item once approved" do
    guarded = Fluxion::ShellCommandStep.new("risky", [
      Fluxion::ShellCommandItem.new(name: "wipe", shell_command: "true", confirm: "confirm"),
    ])
    options = Fluxion::Executor::RunOptions.new(approved: true)
    summary, _, _ = run(profile([phase("base", [guarded] of Fluxion::Step)]), options: options)

    summary.succeeded.should eq(1)
  end

  describe "#awaiting_approval" do
    wipe = Fluxion::ShellCommandStep.new("risky", [
      Fluxion::ShellCommandItem.new(name: "wipe", shell_command: "rm -rf /tmp/x", confirm: "confirm"),
      Fluxion::ShellCommandItem.new(name: "tidy", shell_command: "true"),
    ])
    subject = profile([
      phase("base", [packages("tools", "git")] of Fluxion::Step),
      phase("danger", [wipe] of Fluxion::Step),
    ])
    orchestrator = ->(store : Fluxion::State::Store?) do
      Fluxion::Executor::Orchestrator.new(Fluxion::Executor::FakeShellRunner.new, state: store,
        host: Fluxion::HostFacts.new)
    end

    it "names the confirm items a run without --yes would stop at, before it starts" do
      # The item used to fail where it stood, with `tools` already installed.
      orchestrator.call(nil).awaiting_approval(subject, Fluxion::Executor::RunOptions.new)
        .should eq(["risky/wipe"])
    end

    it "has nothing to say to an approved run, a preview, or a run that leaves the phase out" do
      asked = orchestrator.call(nil)

      asked.awaiting_approval(subject, Fluxion::Executor::RunOptions.new(approved: true)).should be_empty
      asked.awaiting_approval(subject, Fluxion::Executor::RunOptions.new(dry_run: true)).should be_empty
      asked.awaiting_approval(subject, Fluxion::Executor::RunOptions.new(only_phases: ["base"])).should be_empty
    end

    it "does not ask again for an item that is on record as done" do
      with_store do |store|
        run(subject, options: Fluxion::Executor::RunOptions.new(approved: true), store: store)

        orchestrator.call(store).awaiting_approval(subject, Fluxion::Executor::RunOptions.new).should be_empty
        # --force runs it again, so it is asked for again.
        orchestrator.call(store).awaiting_approval(subject,
          Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Force)).should eq(["risky/wipe"])
      end
    end

    it "leaves out a step whose `when` does not hold" do
      guarded = Fluxion::ShellCommandStep.new("risky", [
        Fluxion::ShellCommandItem.new(name: "wipe", shell_command: "true", confirm: "confirm"),
      ])
      guarded.condition = Fluxion::Condition.new(any_commands: ["fluxion-no-such-tool"])

      orchestrator.call(nil).awaiting_approval(profile([phase("danger", [guarded] of Fluxion::Step)]),
        Fluxion::Executor::RunOptions.new).should be_empty
    end
  end

  describe "package batching" do
    # On Debian and Ubuntu every dpkg run fires the man-db, desktop and icon
    # triggers and the update-notifier `apt-check` hook, so one process per
    # package cost 10-180 s each and a 180-package list took an hour. The same
    # list in one `apt-get install` pays that once.
    it "installs every package a step needs in one process" do
      step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git curl jq])
      summary, listener, runner = run(profile([phase("base", [step] of Fluxion::Step)]))

      runner.argv.should eq([["sudo", "apt-get", "install", "-y", "git", "curl", "jq"]])
      summary.succeeded.should eq(3)
      listener.results.map(&.item).should eq(%w[git curl jq])
    end

    it "falls back to one process per package when the batch fails" do
      # One bad name fails the whole transaction, so the batch is only the fast
      # path: the isolation that keeps a typo from losing the rest of the list
      # is still there when it is needed.
      runner = Fluxion::Executor::FakeShellRunner.new.on("broken", 100)
      step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git broken curl])
      summary, _, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner)

      runner.argv.should eq([
        ["sudo", "apt-get", "install", "-y", "git", "broken", "curl"],
        ["sudo", "apt-get", "install", "-y", "git"],
        ["sudo", "apt-get", "install", "-y", "broken"],
        ["sudo", "apt-get", "install", "-y", "curl"],
      ])
      summary.succeeded.should eq(2)
      summary.failed.should eq(1)
    end

    it "retries the whole batch as refresh-upgrade-install when pacman's databases are stale" do
      # One package at a time would repeat the same 404 once per package.
      stale = "error: failed retrieving file 'git-2.52.0-1-x86_64.pkg.tar.zst' from mirror : error: 404\n"
      runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -S --needed", 1, stale)
      step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, %w[git curl])
      summary, _, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner)

      runner.argv.reject { |argv| argv[1]? == "-Qqn" }.should eq([
        ["sudo", "pacman", "-S", "--needed", "--noconfirm", "git", "curl"],
        ["sudo", "pacman", "-Syu", "--noconfirm", "--needed", "git", "curl"],
      ])
      summary.succeeded.should eq(2)
      summary.failed.should eq(0)
    end

    # The retry refreshed the databases and then could not upgrade. One at a
    # time, `pacman -S git` would now succeed — against a system older than
    # its databases.
    it "installs nothing one at a time when that retry failed with upgrades left pending" do
      stale = "error: failed retrieving file 'git-2.52.0-1-x86_64.pkg.tar.zst' from mirror : error: 404\n"
      runner = Fluxion::Executor::FakeShellRunner.new
        .on("pacman -S --needed --noconfirm git curl", 1, stale)
        .on("pacman -Syu", 1, "error: unresolvable package conflicts detected\n")
        .on("pacman -Qu", 0, "glibc 2.40-1 -> 2.41-1\n")
      tools = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, %w[git curl])
      later = Fluxion::PackagesStep.new("later", Fluxion::PackageManager::Pacman, %w[jq])
      summary, listener, _ = run(profile([phase("base", [tools, later] of Fluxion::Step)]), runner)

      runner.argv.count(&.includes?("-S")).should eq(1)
      summary.succeeded.should eq(0)
      summary.failed.should eq(3)
      failures = listener.results.compact_map(&.as?(Fluxion::StepResult::Failure)).uniq!(&.item)
      failures.map(&.item).should eq(%w[git curl jq])
      failures.all?(&.error_message.includes?("not installing against databases newer than the system")).should be_true
      # What the upgrade said is quoted once, not once per package.
      failures.count(&.error_message.includes?("unresolvable package conflicts detected")).should eq(1)
    end

    it "does not fall back to installing one at a time after the user cancelled the batch" do
      cancellation = Fluxion::CancellationSignal.new
      runner = CancellingRunner.new("install -y git curl jq", cancellation)
      runner.on("install -y git curl jq", 130)
      step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git curl jq])
      summary, _, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner,
        cancellation: cancellation)

      runner.argv.should eq([["sudo", "apt-get", "install", "-y", "git", "curl", "jq"]])
      summary.succeeded.should eq(0)
      summary.next_phase.should eq("base")
    end

    it "reports and records every package of a batch that finished as the user cancelled" do
      # Ctrl-C landed while `apt-get install` was finishing and it still exited
      # 0. The loop stopped at its cancellation check before reaching curl and
      # jq, so they were installed but never reported, counted or recorded.
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        cancellation = Fluxion::CancellationSignal.new
        runner = CancellingRunner.new("install -y git curl jq", cancellation)
        step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git curl jq])
        summary, listener, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner,
          store: store, cancellation: cancellation)

        runner.argv.should eq([["sudo", "apt-get", "install", "-y", "git", "curl", "jq"]])
        summary.succeeded.should eq(3)
        listener.results.map(&.item).should eq(%w[git curl jq])
        document = store.load("default")
        %w[git curl jq].each { |name| document.find("tools", name, "package").should_not be_nil }
        summary.next_phase.should eq("base")
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "leaves out what a probe says is already installed" do
      runner = Fluxion::Executor::FakeShellRunner.new
        .available("dpkg-query")
        .on("\\n git", 0, "install ok installed|1:2.43.0-1ubuntu7\n")
      step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git curl jq])
      options = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::LiveReprobe)
      summary, _, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner, options: options)

      runner.argv.reject(&.first.==("dpkg-query"))
        .should eq([["sudo", "apt-get", "install", "-y", "curl", "jq"]])
      summary.skipped.should eq(1)
      summary.succeeded.should eq(2)
      # Each item is probed once, not again after the batch installed it.
      runner.argv.count(&.first.==("dpkg-query")).should eq(3)
    end

    it "runs the pre-install actions first, each on its own" do
      step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git curl],
        actions: [Fluxion::PackageAction.new("update")])
      summary, _, runner = run(profile([phase("base", [step] of Fluxion::Step)]))

      runner.argv.should eq([
        ["sudo", "apt-get", "update"],
        ["sudo", "apt-get", "install", "-y", "git", "curl"],
      ])
      summary.succeeded.should eq(3)
    end

    it "records every package the batch installed" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git curl])
        run(profile([phase("base", [step] of Fluxion::Step)]), store: store)

        document = store.load("default")
        document.find("tools", "git", "package").should_not be_nil
        document.find("tools", "curl", "package").should_not be_nil
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "previews the batch it would run" do
      step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git curl])
      options = Fluxion::Executor::RunOptions.new(dry_run: true)
      summary, listener, runner = run(profile([phase("base", [step] of Fluxion::Step)]), options: options)

      runner.commands.should be_empty
      summary.dry_run.should eq(2)
      previews = listener.results.compact_map(&.as?(Fluxion::StepResult::DryRun))
      previews.first.would_execute.should eq(["sudo", "apt-get", "install", "-y", "git", "curl"])
      previews.last.would_execute.should be_empty
    end

    it "keeps cargo to one crate per process" do
      # Each crate is its own build, so there is no shared cost to save, and
      # `cargo install a b` stops at the first crate that fails to compile.
      step = Fluxion::PackagesStep.new("crates", Fluxion::PackageManager::Cargo, %w[ripgrep fd-find])
      _, _, runner = run(profile([phase("base", [step] of Fluxion::Step)]))

      runner.argv.should eq([["cargo", "install", "--locked", "ripgrep"], ["cargo", "install", "--locked", "fd-find"]])
    end
  end

  describe "a step's probeCommand" do
    skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)

    it "runs every script of a step it said was not done when the step began" do
      # The probe describes the step, not the item. Asked again before each
      # script, it flipped to true as soon as the first script had done its
      # part, and the scripts after it were reported as already installed
      # without ever running.
      step = Fluxion::ShellScriptStep.new("app", [
        Fluxion::ShellScriptItem.new("first", content: "touch /tmp/fluxion-spec-marker"),
        Fluxion::ShellScriptItem.new("second", content: "echo second"),
        Fluxion::ShellScriptItem.new("third", content: "echo third"),
      ], probe_command: FirstItemSatisfiesProbe::PROBE)
      runner = FirstItemSatisfiesProbe.new
      summary, _, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner, options: skipping)

      summary.skipped.should eq(0)
      summary.succeeded.should eq(3)
      runner.probes.should eq(1)
    end

    it "runs every command of a step it said was not done when the step began" do
      step = Fluxion::ShellCommandStep.new("app", [
        Fluxion::ShellCommandItem.new("first", shell_command: "touch /tmp/fluxion-spec-marker"),
        Fluxion::ShellCommandItem.new("second", shell_command: "echo second"),
      ], probe_command: FirstItemSatisfiesProbe::PROBE)
      runner = FirstItemSatisfiesProbe.new
      summary, _, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner, options: skipping)

      summary.skipped.should eq(0)
      summary.succeeded.should eq(2)
      runner.ran?("echo second").should be_true
    end

    it "skips every item of a step it says is done, asking once" do
      step = Fluxion::ShellCommandStep.new("app", [
        Fluxion::ShellCommandItem.new("first", shell_command: "touch /tmp/fluxion-spec-marker"),
        Fluxion::ShellCommandItem.new("second", shell_command: "echo second"),
      ], probe_command: FirstItemSatisfiesProbe::PROBE)
      runner = FirstItemSatisfiesProbe.new(satisfied: true)
      summary, _, _ = run(profile([phase("base", [step] of Fluxion::Step)]), runner, options: skipping)

      summary.skipped.should eq(2)
      runner.argv.size.should eq(1)
    end

    it "is asked again for the next step that declares one" do
      # Settled once per step, not once per run: the second step's probe is
      # its own question, asked after the first step has done its work.
      first = Fluxion::ShellCommandStep.new("install", [
        Fluxion::ShellCommandItem.new("fetch", shell_command: "touch /tmp/fluxion-spec-marker"),
      ], probe_command: FirstItemSatisfiesProbe::PROBE)
      second = Fluxion::ShellCommandStep.new("configure", [
        Fluxion::ShellCommandItem.new("write", shell_command: "echo configure"),
      ], probe_command: FirstItemSatisfiesProbe::PROBE)
      runner = FirstItemSatisfiesProbe.new
      summary, _, _ = run(profile([phase("base", [first, second] of Fluxion::Step)]), runner, options: skipping)

      summary.succeeded.should eq(1)
      summary.skipped.should eq(1)
      runner.probes.should eq(2)
    end
  end

  describe "cancellation" do
    it "announces a cancellation that arrived while a phase was running" do
      # The interrupt almost always lands while a step is mid-flight rather than
      # in the gap between two phases, and the `Cancelled` event is the only
      # thing that makes the reporter say the stop was clean and where to
      # resume. That path used to save the resume point and say nothing.
      cancellation = Fluxion::CancellationSignal.new
      runner = CancellingRunner.new("install -y git", cancellation)
      subject = profile([phase("base", [packages("tools", "git", "curl")] of Fluxion::Step)])

      summary, listener, _ = run(subject, runner, cancellation: cancellation)

      cancelled = listener.events.select(&.kind.cancelled?)
      cancelled.size.should eq(1)
      cancelled.first.step_name.should eq("base")
      summary.next_phase.should eq("base")
      # The signal is cooperative: the item in flight finishes, the next does
      # not start.
      runner.ran?("install -y curl").should be_false
    end

    it "announces a cancellation that arrived during a step that also failed" do
      # A phase that stops on the first failing step used to return `Failed`
      # before anything looked at the signal, so interrupting a run whose
      # current step happened to have a failed item was reported as a failure
      # and recorded no resume point — the user asked to stop and was told
      # something broke.
      cancellation = Fluxion::CancellationSignal.new
      runner = CancellingRunner.new("install -y broken", cancellation)
      runner.on("install -y broken", 1)
      subject = profile([
        phase("base", [packages("tools", "broken", "curl", continue_on_error: false)] of Fluxion::Step,
          continue_on_step_error: false),
      ])

      summary, listener, _ = run(subject, runner, cancellation: cancellation)

      cancelled = listener.events.select(&.kind.cancelled?)
      cancelled.size.should eq(1)
      summary.next_phase.should eq("base")
      summary.failed_phases.should be_empty
    end

    it "announces a cancellation that arrived during a failing source setup" do
      # Same shape one layer up: a source setup that both failed and was
      # interrupted answered "the setups did not succeed", and the traversal
      # returned before the cancellation could be recorded.
      cancellation = Fluxion::CancellationSignal.new
      runner = CancellingRunner.new("epel-release", cancellation)
      runner.on("epel-release", 1)
      setup = packages("epel", "epel-release", continue_on_error: false)
      subject = Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Fedora),
        [phase("base", [packages("tools", "git")] of Fluxion::Step)],
        source_setups: [Fluxion::SourceSetup.new(setup, Fluxion::PackageManager::Dnf)])

      summary, listener, _ = run(subject, runner, cancellation: cancellation)

      listener.events.count(&.kind.cancelled?).should eq(1)
      summary.next_phase.should eq("base")
    end

    it "announces a cancellation that arrived during the source setups" do
      # Cancelling here used to hand "the setups did not succeed" back to the
      # traversal, which returned at once — the one interruption that recorded
      # no resume point and told the user nothing.
      cancellation = Fluxion::CancellationSignal.new
      runner = CancellingRunner.new("install -y epel-release", cancellation)
      subject = Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Fedora),
        [phase("base", [packages("tools", "git")] of Fluxion::Step)],
        source_setups: [
          Fluxion::SourceSetup.new(packages("epel", "epel-release"), Fluxion::PackageManager::Dnf),
          Fluxion::SourceSetup.new(packages("extras", "rpmfusion-free"), Fluxion::PackageManager::Dnf),
        ])

      summary, listener, _ = run(subject, runner, cancellation: cancellation)

      listener.events.count(&.kind.cancelled?).should eq(1)
      summary.next_phase.should eq("base")
      # Neither the remaining setup nor the phase it prepared may run.
      runner.ran?("install -y rpmfusion-free").should be_false
      runner.ran?("install -y git").should be_false
    end

    it "does not treat a phase cancelled during its last step as completed" do
      # Recording it as completed, fingerprint and all, made the next
      # `--skip-already-installed` run skip the items that never ran.
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        cancellation = Fluxion::CancellationSignal.new
        runner = CancellingRunner.new("install -y git", cancellation)
        subject = profile([phase("base", [packages("tools", "git", "curl")] of Fluxion::Step)])

        run(subject, runner, cancellation: cancellation, store: store)

        document = store.load("default")
        document.phases.should be_empty
        document.next_phase.should eq("base")
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "does not report a cancelled phase as completed to the listener" do
      cancellation = Fluxion::CancellationSignal.new
      runner = CancellingRunner.new("install -y git", cancellation)
      subject = profile([phase("base", [packages("tools", "git", "curl")] of Fluxion::Step)])

      _, listener, _ = run(subject, runner, cancellation: cancellation)

      listener.events.any?(&.kind.phase_completed?).should be_false
    end
  end

  describe "state" do
    it "records successful items and completed phases" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        subject = profile([phase("base", [packages("tools", "git")] of Fluxion::Step)])
        run(subject, store: store)

        document = store.load("default")
        document.find("tools", "git", "package").should_not be_nil
        document.phases.map(&.phase).should eq(["base"])
        document.phases.first.completed?.should be_true
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "records nothing for a dry run" do
      # A dry run that claimed work was done would make the next real run skip
      # it, which is the opposite of what a preview is for.
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        subject = profile([phase("base", [packages("tools", "git")] of Fluxion::Step)])
        run(subject, options: Fluxion::Executor::RunOptions.new(dry_run: true), store: store)

        store.exists?("default").should be_false
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "skips a completed phase whose configuration has not changed" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        subject = profile([phase("base", [packages("tools", "git")] of Fluxion::Step)])
        run(subject, store: store)

        skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)
        _, _, second = run(subject, host, options: skipping, store: store)

        second.ran?("install").should be_false
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "runs a completed phase again once its configuration changes" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        run(profile([phase("base", [packages("tools", "git")] of Fluxion::Step)]), store: store)

        # Adding a package changes the fingerprint, so the phase is no longer
        # considered done.
        changed = profile([phase("base", [packages("tools", "git", "curl")] of Fluxion::Step)])
        skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)
        _, _, second = run(changed, host(["curl"]), options: skipping, store: store)

        second.ran?("install -y curl").should be_true
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    it "ignores what state recorded when the run mode says to reprobe" do
      # A characterization test, not a regression one: this passed before the
      # guard moved into `Recorder#recorded` as well. It is here because nothing
      # pinned the rule at all — `RunMode::LiveReprobe` was not constructed
      # anywhere in the suite — and the guard is now the recorder's to keep.
      # `--reprobe` exists for the case where the state file and the machine
      # have drifted apart, so a recorded item must not skip anything: the only
      # evidence that counts is a live probe.
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        subject = profile([phase("base", [packages("tools", "git")] of Fluxion::Step)])
        run(subject, store: store)
        store.load("default").find("tools", "git", "package").should_not be_nil

        reprobing = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::LiveReprobe)
        _, _, second = run(subject, options: reprobing, store: store)

        second.ran?("install -y git").should be_true
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    describe "an assert" do
      # An assert is a guard on the host as it is now. A pass on an earlier run
      # says nothing about this one, so neither the step nor the phase that
      # holds it may be skipped on the strength of what state remembers.
      it "checks its condition again on a run that skips what is already done" do
        directory = File.tempname("fluxion-state")
        store = Fluxion::State::Store.new(directory)

        begin
          guard = Fluxion::AssertStep.new("marker-guard", "test -e /srv/marker", "marker must exist")
          subject = profile([phase("guard", [guard] of Fluxion::Step)])
          skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)
          run(subject, options: skipping, store: store)

          gone = Fluxion::Executor::FakeShellRunner.new.on("test -e /srv/marker", 1)
          summary, _, second = run(subject, runner: gone, options: skipping, store: store)

          second.ran?("test -e /srv/marker").should be_true
          summary.failed_phases.should eq(["guard"])
        ensure
          FileUtils.rm_rf(directory)
        end
      end

      it "is not answered by a pass a state file already recorded" do
        # State files written before this fix hold the assert as a completed
        # item; the next run must not take that as the guard having passed.
        directory = File.tempname("fluxion-state")
        store = Fluxion::State::Store.new(directory)

        begin
          guard = Fluxion::AssertStep.new("marker-guard", "test -e /srv/marker", "marker must exist")
          subject = profile([phase("guard", [guard] of Fluxion::Step)])
          store.update("default") do |document|
            document.record(Fluxion::State::ItemRecord.new(
              profile: "default", step: "marker-guard", item_key: "marker-guard",
              item_type: "assert", completed_at: Time.utc))
          end

          skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)
          _, _, second = run(subject, options: skipping, store: store)

          second.ran?("test -e /srv/marker").should be_true
        ensure
          FileUtils.rm_rf(directory)
        end
      end

      it "is not recorded as done when it passes" do
        directory = File.tempname("fluxion-state")
        store = Fluxion::State::Store.new(directory)

        begin
          guard = Fluxion::AssertStep.new("marker-guard", "test -e /srv/marker", "marker must exist")
          subject = profile([phase("base", [guard, packages("tools", "git")] of Fluxion::Step)])
          run(subject, store: store)

          document = store.load("default")
          document.find("marker-guard", "marker-guard", "assert").should be_nil
          document.find("tools", "git", "package").should_not be_nil
        ensure
          FileUtils.rm_rf(directory)
        end
      end

      it "still lets the rest of its phase be skipped item by item" do
        directory = File.tempname("fluxion-state")
        store = Fluxion::State::Store.new(directory)

        begin
          guard = Fluxion::AssertStep.new("marker-guard", "test -e /srv/marker", "marker must exist")
          subject = profile([phase("base", [guard, packages("tools", "git")] of Fluxion::Step)])
          run(subject, store: store)

          skipping = Fluxion::Executor::RunOptions.new(mode: Fluxion::Executor::RunMode::Converge)
          _, _, second = run(subject, host, options: skipping, store: store)

          second.ran?("test -e /srv/marker").should be_true
          second.ran?("install -y git").should be_false
        ensure
          FileUtils.rm_rf(directory)
        end
      end
    end

    it "records where to resume after an interrupt" do
      directory = File.tempname("fluxion-state")
      store = Fluxion::State::Store.new(directory)

      begin
        subject = profile([
          phase("base", [Fluxion::InterruptStep.new("relogin", "Log out.")] of Fluxion::Step),
          phase("later", [packages("more", "curl")] of Fluxion::Step),
        ])
        run(subject, store: store)

        # The phase the checkpoint is in, not the one after it: steps behind
        # an interrupt in its own phase are reached by walking it again.
        store.load("default").next_phase.should eq("base")
      ensure
        FileUtils.rm_rf(directory)
      end
    end
  end
end

describe Fluxion::State::Fingerprint do
  it "is stable for the same phase" do
    subject = phase("base", [packages("tools", "git")] of Fluxion::Step)
    Fluxion::State::Fingerprint.of(subject).should eq(Fluxion::State::Fingerprint.of(subject))
  end

  it "changes when a pre-install action is edited" do
    # `actions` are verbs that run before the packages — `update`, `upgrade`.
    # They are not packages, so they appear in no item key, and the step has no
    # other input the fingerprint sees. Without them being hashed, swapping
    # `update` for `upgrade` left a completed phase looking untouched and the
    # new action never ran.
    with_actions = ->(action : String) do
      Fluxion::State::Fingerprint.of(phase("base", [
        Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Dnf, ["git"],
          [Fluxion::PackageAction.new(action)]),
      ] of Fluxion::Step))
    end

    with_actions.call("upgrade").should_not eq(with_actions.call("check-update"))
  end

  it "changes when a pre-install action's arguments are edited" do
    with_args = ->(args : Array(String)) do
      Fluxion::State::Fingerprint.of(phase("base", [
        Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Zypper, ["git"],
          [Fluxion::PackageAction.new("dup-from", args)]),
      ] of Fluxion::Step))
    end

    with_args.call(["repo-oss"]).should_not eq(with_args.call(["repo-other"]))
  end

  it "is unchanged for a packages step that declares no actions" do
    # The common case must not churn: a step with no actions has to fingerprint
    # exactly as it did before actions were hashed at all.
    subject = phase("base", [packages("tools", "git")] of Fluxion::Step)
    Fluxion::State::Fingerprint.of(subject).should eq(Fluxion::State::Fingerprint.of(subject))
    packages("tools", "git").content_digest.should be_nil
  end

  it "changes when a named shell command's body is edited" do
    # A shell-command item's key is its `name`. A command that hides behind a
    # stable name — `name: setup` — could be rewritten from `echo one` to
    # anything at all and the phase still hashed the same, so a completed phase
    # was skipped and the new command never ran.
    before = fingerprint_of(Fluxion::ShellCommandStep.new("s",
      [Fluxion::ShellCommandItem.new(name: "setup", shell_command: "echo one")]))
    after = fingerprint_of(Fluxion::ShellCommandStep.new("s",
      [Fluxion::ShellCommandItem.new(name: "setup", shell_command: "echo two")]))

    before.should_not eq(after)
  end

  it "changes when a named shell command's argv is edited" do
    before = fingerprint_of(Fluxion::ShellCommandStep.new("s",
      [Fluxion::ShellCommandItem.new(name: "setup", argv: ["mkdir", "-p", "/a"])]))
    after = fingerprint_of(Fluxion::ShellCommandStep.new("s",
      [Fluxion::ShellCommandItem.new(name: "setup", argv: ["rm", "-rf", "/a"])]))

    before.should_not eq(after)
  end

  it "is unchanged for a bare shell string that is its own item key" do
    # The command is already in the item key, so hashing it again would hand
    # every such profile — which is nearly all of them — a digest where it had
    # none and invalidate completed phases for no gain.
    bare_string = Fluxion::ShellCommandStep.new("s", [Fluxion::ShellCommandItem.shell("true")])

    bare_string.content_digest.should be_nil
  end

  it "changes when an argv vector is re-split without changing its item key" do
    # An argv item always contributes, even when its auto-generated name is the
    # joined command, because the name keeps only the joined text and the text
    # is exactly what loses the vector's boundaries.
    one_word = Fluxion::ShellCommandStep.new("s",
      [Fluxion::ShellCommandItem.new(name: "echo hello world", argv: ["echo", "hello world"])])
    two_words = Fluxion::ShellCommandStep.new("s",
      [Fluxion::ShellCommandItem.new(name: "echo hello world", argv: ["echo hello", "world"])])

    one_word.items.map(&.key).should eq(two_words.items.map(&.key))
    one_word.content_digest.should_not eq(two_words.content_digest)
  end

  it "changes when a bare string is rewritten as the equivalent argv vector" do
    # The two run differently — one through a shell, one exec'd directly — and
    # the parser names them identically, so the fingerprint is the only place
    # that crossing can show up.
    as_string = Fluxion::ShellCommandStep.new("s", [Fluxion::ShellCommandItem.shell("mkdir -p /a")])
    as_argv = Fluxion::ShellCommandStep.new("s",
      [Fluxion::ShellCommandItem.new(name: "mkdir -p /a", argv: ["mkdir", "-p", "/a"])])

    as_string.content_digest.should_not eq(as_argv.content_digest)
  end

  it "changes when a written file's inline content is edited" do
    # The item key is the destination, and nothing else about the file reaches
    # the fingerprint. There is no file-write probe either, so an edited body
    # would have been skipped on every later run rather than caught on the next
    # one.
    with_body = ->(body : String) do
      fingerprint_of(Fluxion::FileWriteStep.new("files",
        [Fluxion::FileWriteItem.new("conf", "/etc/tool.conf", content: body)]))
    end

    with_body.call("enabled=true").should_not eq(with_body.call("enabled=false"))
  end

  it "changes when a written file's mode or owner is edited" do
    with_mode = ->(mode : String) do
      fingerprint_of(Fluxion::FileWriteStep.new("files",
        [Fluxion::FileWriteItem.new("conf", "/etc/tool.conf", content: "x", mode: mode)]))
    end

    with_mode.call("0644").should_not eq(with_mode.call("0600"))
  end

  it "changes when a git config value is edited" do
    # The item key is `global:user.email`, which is the setting's name and not
    # the address it holds, so correcting a mistyped address was invisible.
    with_email = ->(address : String) do
      fingerprint_of(Fluxion::GitConfigStep.new("git", {"user.email" => address}))
    end

    with_email.call("a@example.com").should_not eq(with_email.call("b@example.com"))
  end

  it "changes when a repository's pinned commit is bumped" do
    # The item key is the destination directory, so the one edit this kind
    # exists for — moving `ref` to a newer commit — hashed identically.
    with_ref = ->(ref : String) do
      fingerprint_of(Fluxion::GitRepoStep.new("repos",
        [Fluxion::GitRepo.new("https://example.com/x.git", "/opt/x", ref)]))
    end

    with_ref.call("a" * 40).should_not eq(with_ref.call("b" * 40))
  end

  it "changes when a unit is masked instead of enabled" do
    # The item key is the unit name, so `enabled: true` and `masked: true` —
    # opposite instructions for the same unit — used to hash alike.
    enabled = fingerprint_of(Fluxion::SystemdUnitStep.new("units",
      [Fluxion::SystemdUnit.new("docker", enabled: true, state: Fluxion::SystemdState::Started)]))
    masked = fingerprint_of(Fluxion::SystemdUnitStep.new("units",
      [Fluxion::SystemdUnit.new("docker", enabled: false, state: Fluxion::SystemdState::Stopped, masked: true)]))

    enabled.should_not eq(masked)
  end

  it "changes when a host setting's value is edited" do
    # The item keys are the bare setting names — `timezone`, `hostname` — so
    # moving the machine to another zone left the phase looking unchanged.
    with_timezone = ->(zone : String) do
      fingerprint_of(Fluxion::SystemSettingStep.new("host", timezone: zone))
    end

    with_timezone.call("UTC").should_not eq(with_timezone.call("Europe/Warsaw"))
  end

  it "reports no digest for the host settings a profile left unset" do
    Fluxion::SystemSettingStep.new("host").content_digest.should be_nil
  end

  it "changes when a package is added" do
    before = Fluxion::State::Fingerprint.of(phase("base", [packages("tools", "git")] of Fluxion::Step))
    after = Fluxion::State::Fingerprint.of(phase("base", [packages("tools", "git", "curl")] of Fluxion::Step))
    before.should_not eq(after)
  end

  it "changes when a dependency is added" do
    before = Fluxion::State::Fingerprint.of(phase("a", [] of Fluxion::Step))
    after = Fluxion::State::Fingerprint.of(phase("a", [] of Fluxion::Step, depends_on: ["b"]))
    before.should_not eq(after)
  end

  it "does not collide when adjacent values are rearranged" do
    # Length-prefixing is what stops ["a", "bc"] and ["ab", "c"] hashing alike.
    left = Fluxion::State::Fingerprint.of(phase("a", [packages("s", "ab", "c")] of Fluxion::Step))
    right = Fluxion::State::Fingerprint.of(phase("a", [packages("s", "a", "bc")] of Fluxion::Step))
    left.should_not eq(right)
  end
end

describe "dry-run and interrupts" do
  it "describes an interrupt instead of obeying it" do
    # Stopping at a checkpoint during a preview would leave everything after
    # it undescribed, which is the opposite of what a dry run is for.
    subject = profile([
      phase("base", [
        Fluxion::InterruptStep.new("relogin", "Log out and back in."),
        packages("after", "curl"),
      ] of Fluxion::Step),
    ])

    options = Fluxion::Executor::RunOptions.new(dry_run: true)
    summary, listener, _ = run(subject, options: options)

    summary.paused.should eq(0)
    summary.dry_run.should eq(2)

    previews = listener.results.compact_map(&.as?(Fluxion::StepResult::DryRun))
    previews.map(&.item).should eq(%w[relogin curl])
  end

  it "still halts at an interrupt during a real run" do
    subject = profile([
      phase("base", [
        Fluxion::InterruptStep.new("relogin", "Log out and back in."),
        packages("after", "curl"),
      ] of Fluxion::Step),
    ])
    summary, _, runner = run(subject)

    summary.paused.should eq(1)
    runner.ran?("install -y curl").should be_false
  end

  it "previews the phases behind a logout instead of stopping where the apply will" do
    # A dry run on a fresh machine used to end at the first prompt-logout
    # phase with work in it, exit 0, and say nothing of the rest.
    subject = profile([
      phase("shell", [packages("tools", "zsh")] of Fluxion::Step,
        restart: Fluxion::RestartPolicy::PromptLogout.new("Log out, then re-run.")),
      phase("later", [packages("more", "curl")] of Fluxion::Step),
    ])

    summary, listener, _ = run(subject, options: Fluxion::Executor::RunOptions.new(dry_run: true))

    listener.results.compact_map(&.as?(Fluxion::StepResult::DryRun)).map(&.item).should eq(%w[zsh curl])
    listener.events.find!(&.kind.restart_required?).item.should contain("Log out, then re-run.")
    summary.logout_required?.should be_false
    summary.next_phase.should be_nil
  end
end

describe "an interrupt with a `when` of its own" do
  guarded = ->(tool : String) do
    checkpoint = Fluxion::InterruptStep.new("relogin", "Log in again for the docker group.")
    checkpoint.condition = Fluxion::Condition.new(any_commands: [tool])
    profile([phase("base", [checkpoint, packages("after", "vim")] of Fluxion::Step)])
  end

  it "is not a checkpoint where the guard does not hold: no stop, and not used up" do
    # Obeyed anyway, it stopped the run for nothing and went on record as
    # passed, so it did not stop the run the day the tool arrived.
    with_store do |store|
      summary, listener, runner = run(guarded.call("docker"), store: store)

      summary.paused.should eq(0)
      runner.ran?("install -y vim").should be_true
      listener.results.compact_map(&.as?(Fluxion::StepResult::Skipped)).map(&.reason)
        .should contain("when.none of [docker] is on PATH")
      store.load("default").passed_checkpoints.should be_empty
    end
  end

  it "stops the run where the guard holds" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("docker")
    summary, _, _ = run(guarded.call("docker"), runner)

    summary.paused.should eq(1)
    runner.ran?("install -y vim").should be_false
  end
end

describe "a checkpoint reached by a run that has failures" do
  it "stops the run, but is not passed: the run after the fix stops there properly" do
    # The failure is tolerated and in another phase, so the run reaches the
    # checkpoint — and exits 5, not 75. Whoever acts on that has not been
    # told to log out, and the next run used to walk straight past.
    with_store do |store|
      subject = profile([
        phase("base", [packages("tools", "broken")] of Fluxion::Step),
        phase("session", [
          Fluxion::InterruptStep.new("relogin", "Log out."),
          packages("after", "vim"),
        ] of Fluxion::Step),
      ])
      failing = Fluxion::Executor::FakeShellRunner.new.on("broken", 1)
      summary, listener, _ = run(subject, failing, store: store)

      summary.ok?.should be_false
      summary.paused.should eq(1)
      failing.ran?("install -y vim").should be_false
      listener.results.compact_map(&.as?(Fluxion::StepResult::Paused)).first.message
        .should contain("not counted as passed")
      store.load("default").passed_checkpoints.should be_empty

      fixed = Fluxion::Executor::FakeShellRunner.new
      summary, _, _ = run(subject, fixed, store: store)
      summary.ok?.should be_true
      summary.paused.should eq(1)
      fixed.ran?("install -y vim").should be_false
      store.load("default").passed_checkpoints.should eq(["relogin"])
    end
  end

  it "writes what it recorded even when an error escapes the run" do
    # `Recorder` buffers every success and writes once, so an escaping error
    # used to discard the whole run's state: fifty installed packages recorded
    # as none, and `--skip-already-installed` useless on the next run.
    directory = File.tempname("fluxion-flush")
    begin
      store = Fluxion::State::Store.new(directory)
      # Two steps rather than one list, because a list is installed as one
      # batch and would explode before anything succeeded.
      subject = profile([
        phase("base", [packages("tools", "git"), packages("more", "boom")] of Fluxion::Step),
      ])

      expect_raises(Exception, "unexpected") do
        run(subject, runner: ExplodingRunner.new("boom"), store: store)
      end

      # `git` succeeded before the explosion and must have survived it.
      document = store.load("default")
      document.find("tools", "git", Fluxion::ItemType::Package.json_name).should_not be_nil
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end
