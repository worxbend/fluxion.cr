require "../spec_helper"

# `continueOnError: false` makes the package list a required step: without it
# a failed package is tolerated, and nothing that depends on the phase waits.
private FAILING = ProfileHelpers.manifest_phases(<<-YAML, distribution: "arch")
  - name: base
    steps:
      - name: tools
        kind: pacman-packages
        spec:
          continueOnError: false
          packages: [tree, nope]
  - name: later
    dependsOn: [base]
    steps:
      - name: more
        kind: pacman-packages
        spec:
          packages: [bc]
  YAML

private CHECKPOINT_AFTER_FAILURE = ProfileHelpers.manifest(<<-YAML, distribution: "arch")
  - name: tools
    kind: pacman-packages
    spec:
      packages: [nope]
  - name: relogin
    kind: interrupt
    spec:
      message: Log out and back in.
  YAML

# Nothing is installed yet, and pacman installs anything but `nope`, alone or
# in a batch.
private def pacman : Fluxion::Executor::FakeShellRunner
  Fluxion::Executor::FakeShellRunner.new.available("pacman", "sudo")
    .on("pacman -Q", 1)
    .on("nope", Fluxion::ProcessResult.new(1, "error: target not found: nope"))
end

private def apply(profile : String, arguments : Array(String) = [] of String, & : CliHelpers::Invocation, String ->)
  CliHelpers.in_directory do |directory|
    path = File.join(directory, "profile.yaml")
    File.write(path, profile)
    CliHelpers.with_env({"XDG_STATE_HOME" => File.join(directory, "state")} of String => String?) do
      deps = CliHelpers.offline_deps(pacman, store: Fluxion::State::Store.new(File.join(directory, "data")))
      yield CliHelpers.run(["apply", "-c", path] + arguments, deps), File.join(directory, "state", "fluxion", "runs")
    end
  end
end

describe "fluxion apply --format json" do
  it "prints one document: the counts, every item, the exit code and the log" do
    apply(FAILING, ["--format", "json"]) do |result, runs|
      document = result.json

      result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
      document["exitCode"].should eq(5)
      document["ok"].as_bool.should be_false
      document["mode"].should eq("apply")
      document["summary"]["changed"].should eq(1)
      document["summary"]["failed"].should eq(1)
      document["blockedPhases"].as_a.should eq(["later"])
      document["logFile"].as_s.should start_with(runs)

      failed = document["items"].as_a.find!(&.["key"].== "nope")
      failed["phase"].should eq("base")
      failed["step"].should eq("tools")
      failed["result"].should eq("failed")
      failed["exitCode"].should eq(1)
      failed["message"].as_s.should contain("target not found")
    end
  end

  it "prints nothing but the document, so it can be piped to a parser" do
    apply(FAILING, ["--format", "json"]) do |result, _|
      result.stdout.lines.size.should eq(1)
      result.stdout.should_not contain("Summary:")
    end
  end

  it "streams events as ndjson and closes with the summary" do
    apply(FAILING, ["--format", "ndjson"]) do |result, _|
      events = result.stdout.lines.map { |line| JSON.parse(line) }
      events.last["event"].should eq("summary")
      events.last["exitCode"].should eq(5)
      events.any? { |event| event["event"] == "item-completed" && event["key"] == "nope" }.should be_true
      events.any? { |event| event["event"] == "phase-blocked" && event["phase"] == "later" }.should be_true
    end
  end
end

describe "fluxion apply, the run log" do
  it "writes a log for a live run and prints its path when the run failed" do
    apply(FAILING) do |result, runs|
      logs = Dir.children(runs)
      logs.size.should eq(1)
      result.stdout.should contain("Log: #{File.join(runs, logs.first)}")
      File.read(File.join(runs, logs.first)).should contain("item tools/nope: FAILED (exit 1)")
    end
  end

  it "writes nothing for a dry run" do
    apply(FAILING, ["--dry-run"]) do |result, runs|
      result.exit_code.success?.should be_true
      Dir.exists?(runs).should be_false
      result.stdout.should contain("would run")
    end
  end
end

describe "fluxion apply, exit codes" do
  it "reports a failure before a checkpoint as a failure, not as the checkpoint" do
    # 75 tells a wrapper to log in again and carry on; over a failed step
    # that would continue on a broken base.
    apply(CHECKPOINT_AFTER_FAILURE) do |result, _|
      result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
    end
  end

  it "treats a phase the profile does not have as a bad argument" do
    apply(FAILING, ["--phase", "nope"]) do |result, _|
      result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
      result.stderr.should contain("Unknown phase: nope")
      result.stderr.should contain("This profile has: base, later")
    end
    apply(FAILING, ["--from-phase", "nope"]) do |result, _|
      result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    end
  end
end

describe "fluxion diff --exit-code" do
  profile = ProfileHelpers.manifest(<<-YAML, distribution: "arch")
    - name: tools
      kind: pacman-packages
      spec:
        packages: [tree]
    YAML

  it "exits 10 when the host differs from the profile, and 0 without the flag" do
    ProfileHelpers.with_profile(profile) do |path|
      missing = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q", 1)
      CliHelpers.run(["diff", "-c", path], CliHelpers.offline_deps(missing)).exit_code.success?.should be_true

      flagged = CliHelpers.run(["diff", "-c", path, "--exit-code", "--format", "json"], CliHelpers.offline_deps(missing))
      flagged.exit_code.should eq(Fluxion::CLI::ExitCode::ChangesPending)
      flagged.exit_code.value.should eq(10)
      flagged.json["inSync"].as_bool.should be_false
      flagged.json["configPath"].should eq(path)

      status = CliHelpers.run(["status", "-c", path, "--exit-code"], CliHelpers.offline_deps(missing))
      status.exit_code.should eq(Fluxion::CLI::ExitCode::ChangesPending)
    end
  end

  it "exits 0 when nothing differs" do
    ProfileHelpers.with_profile(profile) do |path|
      present = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q", 0, "tree 2.2.1-1\n")
      result = CliHelpers.run(["diff", "-c", path, "--exit-code", "--format", "json"], CliHelpers.offline_deps(present))
      result.exit_code.success?.should be_true
      result.json["inSync"].as_bool.should be_true
    end
  end

  it "does not report a profile that cannot be loaded as drift" do
    CliHelpers.run(["diff", "-c", "/nonexistent.yaml", "--exit-code"]).exit_code
      .should eq(Fluxion::CLI::ExitCode::ConfigurationError)
  end
end
