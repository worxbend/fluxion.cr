require "../spec_helper"

# `apply` and its read-only views, driven end to end with a fake runner and a
# throwaway state directory: the flags, the exit codes and the words a user
# sees, which the orchestrator specs cannot reach.

private record Invocation, exit_code : Fluxion::CLI::ExitCode, stdout : String, stderr : String do
  def json : JSON::Any
    JSON.parse(stdout)
  end
end

private def with_state(& : Fluxion::State::Store -> T) : T forall T
  directory = File.tempname("fluxion-apply-state")
  begin
    yield Fluxion::State::Store.new(directory)
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def invoke(arguments : Array(String), profile : String, store : Fluxion::State::Store,
                   runner : Fluxion::Executor::FakeShellRunner = Fluxion::Executor::FakeShellRunner.new) : Invocation
  ProfileHelpers.with_profile(profile) do |path|
    output = IO::Memory.new
    errors = IO::Memory.new
    deps = Fluxion::CLI::Deps.new(runner: runner, store: store, host_facts: ProfileHelpers.arch_host)
    code = Fluxion::CLI::Style.with_color(false) do
      Fluxion::CLI::App.new(Fluxion::CLI::GlobalOptions.new, output, errors, deps)
        .run(arguments + ["-c", path])
    end
    Invocation.new(code, output.to_s, errors.to_s)
  end
end

# A profile for an Arch host, with `phases` as the body of `spec.phases`.
private def profile(name : String, phases : String) : String
  header = [
    "apiVersion: initkit.io/v1alpha1",
    "kind: WorkstationProfile",
    "metadata:",
    "  name: #{name}",
    "spec:",
    "  target:",
    "    os:",
    "      distribution: arch",
    "  phases:",
  ]
  (header + phases.lines.map { |line| "    #{line}" }).join("\n") + "\n"
end

private ONE_OFF = profile("one-off", <<-YAML)
  - name: base
    steps:
      - name: setup
        kind: commands
        spec:
          commands: ["echo once"]
  YAML

private CHECKPOINT = profile("checkpoint", <<-YAML)
  - name: session
    steps:
      - name: before
        kind: commands
        spec:
          commands: ["echo before"]
      - name: relogin
        kind: interrupt
        spec:
          message: Log out and back in.
      - name: after
        kind: commands
        spec:
          commands: ["echo after"]
  YAML

private GUARDED = profile("guarded", <<-YAML)
  - name: base
    steps:
      - name: needs-jq
        kind: commands
        when:
          commands: [jq]
        spec:
          commands: ["jq --version"]
      - name: fedora-only
        kind: commands
        when:
          distribution: fedora
        spec:
          commands: ["echo fedora"]
  YAML

describe Fluxion::CLI::ApplyCommand do
  # `apply` refuses to run as root, so none of this can be driven there.
  before_each { pending! "apply refuses to run as root" if Fluxion::Host.root? }

  it "does nothing on a second apply, and says the work was skipped" do
    with_state do |store|
      invoke(["apply", "--no-tui"], ONE_OFF, store).exit_code.should eq(Fluxion::CLI::ExitCode::Success)

      runner = Fluxion::Executor::FakeShellRunner.new
      second = invoke(["apply", "--no-tui"], ONE_OFF, store, runner)

      second.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
      second.stdout.should contain("Summary: 0 changed · 1 unchanged · 0 skipped · 0 failed")
      runner.ran?("echo once").should be_false
    end
  end

  it "runs it again with --force" do
    with_state do |store|
      invoke(["apply", "--no-tui"], ONE_OFF, store)

      runner = Fluxion::Executor::FakeShellRunner.new
      forced = invoke(["apply", "--no-tui", "--force"], ONE_OFF, store, runner)

      forced.stdout.should contain("Summary: 1 changed")
      runner.ran?("echo once").should be_true
    end
  end

  it "still accepts --skip-already-installed, which is now what apply does anyway" do
    with_state do |store|
      result = invoke(["apply", "--no-tui", "--skip-already-installed"], ONE_OFF, store)
      result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
    end
  end

  it "refuses --force together with --re-probe" do
    with_state do |store|
      result = invoke(["apply", "--no-tui", "--force", "--re-probe"], ONE_OFF, store)
      result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    end
  end

  it "keeps state under the profile's own name" do
    with_state do |store|
      invoke(["apply", "--no-tui"], ONE_OFF, store)

      store.exists?("one-off").should be_true
      store.exists?("default").should be_false
    end
  end

  it "keeps state under --profile when one is given" do
    with_state do |store|
      invoke(["apply", "--no-tui", "--profile", "laptop"], ONE_OFF, store)
      store.exists?("laptop").should be_true
    end
  end

  it "probes under --probe-only, and changes nothing" do
    with_state do |store|
      invoke(["apply", "--no-tui"], ONE_OFF, store)

      runner = Fluxion::Executor::FakeShellRunner.new
      result = invoke(["apply", "--no-tui", "--probe-only"], ONE_OFF, store, runner)

      # It used to probe nothing and list every item as "would run".
      result.stdout.should contain("Summary: 0 would run · 1 unchanged · 0 skipped · 0 failed")
      runner.ran?("echo once").should be_false
    end
  end

  describe "at a checkpoint" do
    it "exits 75 and prints the command that carries on" do
      with_state do |store|
        result = invoke(["apply", "--no-tui"], CHECKPOINT, store)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::Paused)
        result.stdout.should match(/^Resume with: fluxion apply -c \S+profile\.yaml --no-tui$/m)
      end
    end

    it "prints a command that resumes the run that was asked for" do
      # Rebuilt from -c and three flags, the pasted command applied every
      # phase where one had been chosen, and was refused outright where the
      # run had needed --allow-foreign-steps.
      with_state do |store|
        result = invoke(["apply", "--no-tui", "--phase", "session", "--yes", "--allow-foreign-steps", "--profile", "laptop"],
          CHECKPOINT, store)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::Paused)
        result.stdout.should match(
          /^Resume with: fluxion apply -c \S+profile\.yaml --phase=session --yes --profile=laptop --allow-foreign-steps --no-tui$/m)
      end
    end

    it "leaves --force out of the resume command, which is for what is not done" do
      with_state do |store|
        result = invoke(["apply", "--no-tui", "--force", "--from-phase", "session"], CHECKPOINT, store)
        result.stdout.should match(/^Resume with: fluxion apply -c \S+profile\.yaml --from-phase=session --no-tui$/m)
      end
    end

    it "carries on past it on the next apply and exits 0" do
      with_state do |store|
        invoke(["apply", "--no-tui"], CHECKPOINT, store)

        runner = Fluxion::Executor::FakeShellRunner.new
        result = invoke(["apply", "--no-tui"], CHECKPOINT, store, runner)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
        result.stdout.should_not contain("Resume with:")
        runner.ran?("echo before").should be_false
        runner.ran?("echo after").should be_true
      end
    end

    it "stops a run again once `state forget --item` names it" do
      with_state do |store|
        invoke(["apply", "--no-tui"], CHECKPOINT, store)

        forgotten = invoke(["state", "forget", "--item", "relogin"], CHECKPOINT, store)
        forgotten.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
        forgotten.stdout.should contain("Forgot checkpoint 'relogin'")

        invoke(["apply", "--no-tui"], CHECKPOINT, store).exit_code.should eq(Fluxion::CLI::ExitCode::Paused)
        invoke(["state", "forget", "--item", "no-such"], CHECKPOINT, store)
          .exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
      end
    end

    it "exits 5, not 75, when something failed before it" do
      # 75 tells a wrapper "log out and carry on". Over a failed step that is
      # the wrong thing to be told.
      with_state do |store|
        runner = Fluxion::Executor::FakeShellRunner.new.on("echo before", 1)
        result = invoke(["apply", "--no-tui"], CHECKPOINT, store, runner)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
        result.stdout.should contain("checkpoint not reached")
        runner.ran?("echo after").should be_false
      end
    end

    it "describes the checkpoint in a dry run without exiting 75" do
      with_state do |store|
        result = invoke(["dry-run", "--no-tui"], CHECKPOINT, store)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
        result.stdout.should contain("echo after")
        result.stdout.should_not contain("Resume with:")
      end
    end
  end

  describe "a sudo nothing foresaw" do
    hidden = profile("hidden", <<-YAML)
      - name: base
        steps:
          - name: sneaky
            kind: commands
            spec:
              commands:
                - name: assembled
                  run: 'escalate=su; "${escalate}do" true'
      YAML

    it "says, when sudo then fails for want of a password, how to have it asked for up front" do
      # Without a terminal sudo's own line is all there was: "a terminal is
      # required", for a run that never offered to ask.
      with_state do |store|
        runner = Fluxion::Executor::FakeShellRunner.new
          .on("escalate=su", 1, "sudo: a terminal is required to read the password\nsudo: a password is required\n")
        result = invoke(["apply", "--no-tui"], hidden, store, runner)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
        result.stdout.should contain("Warning: sudo wanted a password in sneaky/assembled")
        result.stdout.should contain("spec.policy.requireSudo: true")
      end
    end

    it "says nothing of the kind about any other failure" do
      with_state do |store|
        runner = Fluxion::Executor::FakeShellRunner.new.on("escalate=su", 1, "sudo: unknown user builder\n")
        result = invoke(["apply", "--no-tui"], hidden, store, runner)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
        result.stdout.should_not contain("sudo wanted a password")
      end
    end
  end

  describe "an item that declares `confirm`" do
    guarded = profile("guarded", <<-YAML)
      - name: base
        steps:
          - name: groundwork
            kind: commands
            spec:
              commands: ["echo groundwork"]
          - name: wipe
            kind: commands
            spec:
              commands:
                - name: wipe-scratch
                  run: "echo wiped"
                  confirm: true
      - name: later
        steps:
          - name: tidy
            kind: commands
            spec:
              commands: ["echo tidy"]
      YAML

    it "has the run refused before it starts when there is no --yes" do
      # It ran `groundwork`, then failed at the item.
      with_state do |store|
        runner = Fluxion::Executor::FakeShellRunner.new
        result = invoke(["apply", "--no-tui"], guarded, store, runner)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
        result.stderr.should contain("wipe/wipe-scratch")
        result.stderr.should contain("--yes")
        result.stderr.should contain("Nothing was changed")
        runner.ran?("echo groundwork").should be_false
        store.exists?("guarded").should be_false
      end
    end

    it "runs with --yes, and then has nothing left to approve" do
      with_state do |store|
        invoke(["apply", "--no-tui", "--yes"], guarded, store).exit_code.should eq(Fluxion::CLI::ExitCode::Success)
        invoke(["apply", "--no-tui"], guarded, store).exit_code.should eq(Fluxion::CLI::ExitCode::Success)
      end
    end

    it "does not stand in the way of a phase that holds none" do
      with_state do |store|
        runner = Fluxion::Executor::FakeShellRunner.new
        result = invoke(["apply", "--no-tui", "--phase", "later"], guarded, store, runner)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
        runner.ran?("echo tidy").should be_true
      end
    end

    it "is pointed out by a dry run, which needs no approval" do
      with_state do |store|
        result = invoke(["dry-run"], guarded, store)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
        result.stdout.should contain("declares `confirm`: an apply runs this only with --yes")
      end
    end
  end

  it "exits 2 for a --phase that names no phase" do
    with_state do |store|
      result = invoke(["apply", "--no-tui", "--phase", "nope"], ONE_OFF, store)

      result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
      result.stderr.should contain("Unknown phase: nope")
    end
  end

  it "prints a state warning in the summary" do
    directory = File.tempname("fluxion-apply-state")
    File.write(directory, "")
    begin
      result = invoke(["apply", "--no-tui"], ONE_OFF, Fluxion::State::Store.new(directory))

      result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
      # Said once, however many items could not be recorded.
      result.stdout.scan("Warning: State was not saved").size.should eq(1)
    ensure
      File.delete(directory)
    end
  end

  describe "a `when` guard on a command" do
    it "keeps the step in the profile and skips it at run time while the tool is missing" do
      with_state do |store|
        result = invoke(["apply", "--no-tui"], GUARDED, store)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
        result.stdout.should contain("skipped: when.jq is not on PATH")
        # A guard on the host itself is still settled when the profile loads.
        result.stdout.should_not contain("echo fedora")
      end
    end

    it "runs the step once the tool is there" do
      with_state do |store|
        runner = Fluxion::Executor::FakeShellRunner.new.available("jq")
        invoke(["apply", "--no-tui"], GUARDED, store, runner)

        runner.ran?("jq --version").should be_true
      end
    end

    it "is not counted as missing by status while it does not apply" do
      with_state do |store|
        summary = invoke(["status", "--format", "json"], GUARDED, store).json["summary"]

        summary["total"].as_i.should eq(0)
        summary["missing"].as_i.should eq(0)
      end
    end
  end
end

describe Fluxion::CLI::StatusCommand do
  describe "an item nothing can probe" do
    it "is to be applied before the first apply, and applied after it" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      with_state do |store|
        before = invoke(["status", "--format", "json"], ONE_OFF, store).json
        before["summary"]["missing"].as_i.should eq(1)
        before["summary"]["unknown"].as_i.should eq(0)
        before["items"][0]["detail"].as_s.should contain("not applied yet")

        invoke(["apply", "--no-tui"], ONE_OFF, store)

        after = invoke(["status", "--format", "json"], ONE_OFF, store).json
        after["summary"]["installed"].as_i.should eq(1)
        after["summary"]["unknown"].as_i.should eq(0)
        after["items"][0]["detail"].as_s.should contain("from state")
      end
    end
  end

  it "exits 10 under --exit-code while something differs, and 0 otherwise" do
    pending! "apply refuses to run as root" if Fluxion::Host.root?

    with_state do |store|
      invoke(["diff", "--exit-code"], ONE_OFF, store).exit_code.should eq(Fluxion::CLI::ExitCode::ChangesPending)
      invoke(["status", "--exit-code"], ONE_OFF, store).exit_code.should eq(Fluxion::CLI::ExitCode::ChangesPending)
      # Without the flag the listing is all that was asked for.
      invoke(["diff"], ONE_OFF, store).exit_code.should eq(Fluxion::CLI::ExitCode::Success)

      invoke(["apply", "--no-tui"], ONE_OFF, store)

      invoke(["diff", "--exit-code"], ONE_OFF, store).exit_code.should eq(Fluxion::CLI::ExitCode::Success)
    end
  end

  it "does not count a record of something no longer declared as out of sync" do
    pending! "apply refuses to run as root" if Fluxion::Host.root?

    with_state do |store|
      invoke(["apply", "--no-tui"], ONE_OFF, store)
      store.update("one-off") do |document|
        document.record(Fluxion::State::ItemRecord.new(
          profile: "one-off", step: "dropped", item_key: "old-tool",
          item_type: "package", completed_at: Time.utc))
      end

      result = invoke(["diff", "--exit-code", "--format", "json"], ONE_OFF, store)

      result.json["summary"]["stateOnly"].as_i.should eq(1)
      result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
    end
  end
end

describe Fluxion::CLI::PlanCommand do
  it "calls a checkpoint what it is, not a step whose `when` is unmet" do
    with_state do |store|
      result = invoke(["plan"], CHECKPOINT, store)

      result.stdout.should match(/relogin\s+stops the run once/)
      result.stdout.should contain("Plan: 2 to run · 0 up to date · 0 unknown")
    end
  end

  it "gives the reason a guarded step would be skipped right now" do
    with_state do |store|
      result = invoke(["plan"], GUARDED, store)

      result.stdout.should contain("skipped: when.jq is not on PATH")
    end
  end

  it "says what an apply would leave alone" do
    pending! "apply refuses to run as root" if Fluxion::Host.root?

    with_state do |store|
      invoke(["plan"], ONE_OFF, store).stdout.should contain("Plan: 1 to run · 0 up to date · 0 unknown")

      invoke(["apply", "--no-tui"], ONE_OFF, store)

      after = invoke(["plan"], ONE_OFF, store)
      after.stdout.should contain("up to date")
      after.stdout.should contain("Plan: 0 to run · 1 up to date · 0 unknown")
    end
  end

  it "lists every item as declared under --no-probe, without asking the host" do
    with_state do |store|
      runner = Fluxion::Executor::FakeShellRunner.new
      result = invoke(["plan", "--no-probe"], ONE_OFF, store, runner)

      result.stdout.should contain("would run")
      result.stdout.should_not contain("Plan:")
      runner.commands.should be_empty
    end
  end
end

describe Fluxion::State::Store do
  it "names a profile's state after its metadata.name, made safe for a filename" do
    Fluxion::State::Store.name_for("dev-laptop").should eq("dev-laptop")
    Fluxion::State::Store.name_for("Dev Laptop (work)").should eq("Dev-Laptop-work")
    Fluxion::State::Store.name_for("../../etc/passwd").should eq("etc-passwd")
    Fluxion::State::Store.name_for("  ").should eq("default")
  end

  it "accepts every name it produces" do
    store = Fluxion::State::Store.new(File.tempname("fluxion-names"))
    ["a..b", "x/../y", ".hidden.", "ünïcödé", "a b"].each do |name|
      store.path(Fluxion::State::Store.name_for(name)).should end_with(".state.json")
    end
  end
end

describe Fluxion::CLI::InterruptLadder do
  it "stops after the item, then stops the command, then exits" do
    ladder = Fluxion::CLI::InterruptLadder.new

    ladder.press(first: true, running: true).should eq(Fluxion::CLI::InterruptLadder::Step::StopAfterItem)
    ladder.press(first: false, running: true).should eq(Fluxion::CLI::InterruptLadder::Step::StopCommand)
    ladder.press(first: false, running: true).should eq(Fluxion::CLI::InterruptLadder::Step::Exit)
  end

  it "waits for the clean stop when the second press finds nothing to stop" do
    # It exited on the spot: no summary, no resume hint, an unfinished log —
    # for a run that was already on its way out.
    ladder = Fluxion::CLI::InterruptLadder.new

    ladder.press(first: true, running: false).should eq(Fluxion::CLI::InterruptLadder::Step::StopAfterItem)
    ladder.press(first: false, running: false).should eq(Fluxion::CLI::InterruptLadder::Step::Wait)
    ladder.press(first: false, running: false).should eq(Fluxion::CLI::InterruptLadder::Step::Exit)
  end

  it "still stops a command that started after the press that waited" do
    ladder = Fluxion::CLI::InterruptLadder.new

    ladder.press(first: true, running: false)
    ladder.press(first: false, running: false).should eq(Fluxion::CLI::InterruptLadder::Step::Wait)
    ladder.press(first: false, running: true).should eq(Fluxion::CLI::InterruptLadder::Step::StopCommand)
    ladder.press(first: false, running: true).should eq(Fluxion::CLI::InterruptLadder::Step::Exit)
  end
end
