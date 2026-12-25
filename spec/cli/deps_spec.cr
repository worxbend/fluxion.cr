require "../spec_helper"

# What the composition root buys: commands that reach the outside world can now
# be driven end to end with fakes.
#
# Before `Deps`, every one of these called `SystemShellRunner.new` or
# `State::Store.new` inline, so `spec/cli/commands_spec.cr` could only cover the
# five commands that never touch a runner — `apply`, `status`, `doctor`,
# `tools` and `generate` had no spec file at all.
private def with_profile(body : String, & : String -> T) : T forall T
  directory = File.tempname("fluxion-deps")
  Dir.mkdir_p(directory)
  path = File.join(directory, "profile.yaml")
  File.write(path, body)
  begin
    yield path
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def with_state(& : Fluxion::State::Store -> T) : T forall T
  directory = File.tempname("fluxion-deps-state")
  begin
    yield Fluxion::State::Store.new(directory)
  ensure
    FileUtils.rm_rf(directory)
  end
end

private record Invocation, exit_code : Fluxion::CLI::ExitCode, stdout : String, stderr : String

private def invoke(arguments : Array(String), deps : Fluxion::CLI::Deps) : Invocation
  output = IO::Memory.new
  errors = IO::Memory.new
  code = Fluxion::CLI::Style.with_color(false) do
    Fluxion::CLI::App.new(Fluxion::CLI::GlobalOptions.new, output, errors, deps).run(arguments)
  end
  Invocation.new(code, output.to_s, errors.to_s)
end

private ONE_COMMAND = <<-YAML
  apiVersion: initkit.io/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: deps-spec
  spec:
    target:
      os:
        distribution: fedora
    phases:
      - name: base
        steps:
          - name: tools
            kind: commands
            spec:
              commands: ["true"]
  YAML

describe Fluxion::CLI::Deps do
  it "hands every command the same runner" do
    runner = Fluxion::Executor::FakeShellRunner.new
    deps = Fluxion::CLI::Deps.new(runner: runner)

    deps.runner.should be(runner)
    deps.tool_broker.should be_a(Fluxion::Executor::ToolBroker)
    deps.git.should be_a(Fluxion::Registry::Git)
  end

  it "defaults to the real collaborators" do
    Fluxion::CLI::Deps.new.runner.should be_a(Fluxion::Executor::SystemShellRunner)
  end

  describe "apply, driven with a fake runner" do
    it "runs the profile's commands without spawning anything" do
      # `apply` refuses to run as root — a run that mutates the host as root
      # cannot drop back to the user's account for the steps that must not be
      # root-owned, so it would leave a half-root home directory. CI runs
      # inside a container as root, where the command therefore exits before
      # the injection these specs are about ever happens.
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new

      with_state do |store|
        with_profile(ONE_COMMAND) do |path|
          result = invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          runner.ran?("true").should be_true
          result.stdout.should contain("1 ok")
        end
      end
    end

    it "reports a failing command and exits non-zero" do
      # `apply` refuses to run as root — a run that mutates the host as root
      # cannot drop back to the user's account for the steps that must not be
      # root-owned, so it would leave a half-root home directory. CI runs
      # inside a container as root, where the command therefore exits before
      # the injection these specs are about ever happens.
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new.on("true", 1)

      with_state do |store|
        with_profile(ONE_COMMAND) do |path|
          result = invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
          result.stdout.should contain("1 failed")
        end
      end
    end

    it "exits 75 at a logout checkpoint, and 0 once the phase is recorded" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new
      profile = ONE_COMMAND.sub("- name: base\n", "- name: base\n      restartPolicy:\n        type: prompt-logout\n")
      profile.should contain("prompt-logout")

      with_state do |store|
        with_profile(profile) do |path|
          first = invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store))
          first.exit_code.should eq(Fluxion::CLI::ExitCode::Paused)
          first.stdout.should contain("Restart required")

          second = invoke(["apply", "--no-tui", "--skip-already-installed", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store))
          second.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          second.stdout.should_not contain("Restart required")
        end
      end
    end

    it "exits 0, not 75, when a logout phase holding an assert has nothing left to run" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new
      profile = ONE_COMMAND
        .sub("- name: base\n", "- name: base\n      restartPolicy:\n        type: prompt-logout\n")
        .+("\n        - name: guard\n          kind: assert\n          spec:\n            command: \"test -n ok\"\n")
      profile.should contain("kind: assert")

      with_state do |store|
        with_profile(profile) do |path|
          first = invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store))
          first.exit_code.should eq(Fluxion::CLI::ExitCode::Paused)

          second = invoke(["apply", "--no-tui", "--skip-already-installed", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store))
          second.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          second.stdout.should_not contain("Restart required")
          runner.ran?("test -n ok").should be_true
        end
      end
    end

    it "records what it ran into the injected store" do
      # `apply` refuses to run as root — a run that mutates the host as root
      # cannot drop back to the user's account for the steps that must not be
      # root-owned, so it would leave a half-root home directory. CI runs
      # inside a container as root, where the command therefore exits before
      # the injection these specs are about ever happens.
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new

      with_state do |store|
        with_profile(ONE_COMMAND) do |path|
          invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store))

          # Under the profile's own name, not a "default" every profile shares.
          store.load("deps-spec").items.map(&.item_key).should contain("true")
          store.exists?("default").should be_false
        end
      end
    end

    it "changes nothing on the host during a dry run" do
      runner = Fluxion::Executor::FakeShellRunner.new

      with_state do |store|
        with_profile(ONE_COMMAND) do |path|
          result = invoke(["dry-run", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          runner.commands.should be_empty
          # A read-only run records nothing: state claiming work was done would
          # make the next real run skip it.
          store.exists?("deps-spec").should be_false
        end
      end
    end
  end

  describe "state, driven with an injected store" do
    it "reads the store it was given rather than the user's real one" do
      # Same reason as the `apply` specs above: this one has to apply first in
      # order to have any state to read back.
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new

      with_state do |store|
        with_profile(ONE_COMMAND) do |path|
          deps = Fluxion::CLI::Deps.new(runner: runner, store: store)
          invoke(["apply", "--no-tui", "-c", path], deps)

          # No name given: `state` follows `-c` to the profile's own state.
          result = invoke(["state", "show", "-c", path], deps)
          result.stdout.should contain("true")
        end
      end
    end
  end
end
