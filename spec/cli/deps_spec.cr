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

private NEEDS_ROOT = <<-YAML
  apiVersion: initkit.io/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: deps-spec-root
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
      - name: system
        steps:
          - name: root-directory
            kind: commands
            spec:
              commands:
                - name: mkdir
                  argv: [sudo, install, -d, /opt/deps-spec]
  YAML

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
          result.stdout.should contain("1 changed")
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

    it "refuses before running anything when a step needs root and sudo cannot be had" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new
      sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: false, askpass: false)

      with_state do |store|
        with_profile(NEEDS_ROOT) do |path|
          result = invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store, sudo: sudo))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::PrivilegeError)
          result.exit_code.value.should eq(77)
          result.stderr.should contain("1 step needs root (root-directory)")
          result.stderr.should contain("Nothing was changed")
          # Not even the unprivileged step that comes first.
          runner.commands.should be_empty
        end
      end
    end

    it "asks sudo once, then runs everything, when the password is accepted" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new
      sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true)

      with_state do |store|
        with_profile(NEEDS_ROOT) do |path|
          result = invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store, sudo: sudo))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          sudo.asked.count(:terminal).should eq(1)
          result.stderr.should contain("sudo will ask for your password once")
          runner.ran?("sudo install -d /opt/deps-spec").should be_true
        end
      end
    end

    it "does not ask again for a root command that is already on record" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new
      sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true)

      with_state do |store|
        with_profile(NEEDS_ROOT) do |path|
          deps = Fluxion::CLI::Deps.new(runner: runner, store: store, sudo: sudo)
          invoke(["apply", "--no-tui", "-c", path], deps).exit_code.should eq(Fluxion::CLI::ExitCode::Success)

          # Nothing probes `sudo install -d`; having run it is all there is to
          # go on, and it is what the run itself goes on. Asking the probes
          # alone prompted for a password on every apply, to then do nothing.
          second = invoke(["apply", "--no-tui", "-c", path], deps)

          second.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          sudo.asked.count(:terminal).should eq(1)
          second.stderr.should_not contain("needs root")
          # `--force` runs it again, and so asks again.
          later = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true)
          invoke(["apply", "--no-tui", "--force", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store, sudo: later))
          later.asked.count(:terminal).should eq(1)
        end
      end
    end

    it "never touches sudo when nothing selected needs root" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new
      sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: false)

      with_state do |store|
        with_profile(NEEDS_ROOT) do |path|
          result = invoke(["apply", "--no-tui", "--phase", "base", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store, sudo: sudo))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          sudo.asked.should be_empty
        end
      end
    end

    it "never touches sudo for a dry run" do
      runner = Fluxion::Executor::FakeShellRunner.new
      sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: false)

      with_state do |store|
        with_profile(NEEDS_ROOT) do |path|
          result = invoke(["dry-run", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store, sudo: sudo))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          sudo.asked.should be_empty
        end
      end
    end

    it "leaves sudo alone when the profile says requireSudo: false" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new
      sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: false)
      profile = NEEDS_ROOT.sub("  phases:\n", "  policy:\n    requireSudo: false\n  phases:\n")
      profile.should contain("requireSudo")

      with_state do |store|
        with_profile(profile) do |path|
          result = invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store, sudo: sudo))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
          sudo.asked.should be_empty
          runner.ran?("sudo install -d /opt/deps-spec").should be_true
        end
      end
    end

    it "asks up front for a profile that says requireSudo: true, whatever its steps look like" do
      pending! "apply refuses to run as root" if Fluxion::Host.root?

      runner = Fluxion::Executor::FakeShellRunner.new
      sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: false)
      profile = ONE_COMMAND.sub("  phases:\n", "  policy:\n    requireSudo: true\n  phases:\n")
      profile.should contain("requireSudo")

      with_state do |store|
        with_profile(profile) do |path|
          result = invoke(["apply", "--no-tui", "-c", path],
            Fluxion::CLI::Deps.new(runner: runner, store: store, sudo: sudo))

          result.exit_code.should eq(Fluxion::CLI::ExitCode::PrivilegeError)
          result.stderr.should contain("policy.requireSudo")
          runner.commands.should be_empty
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

  describe "doctor, on what apply would find when it asks for root" do
    it "passes an account that needs no password" do
      pending! "doctor reports root itself, not sudo" if Fluxion::Host.root?

      with_profile(ONE_COMMAND) do |path|
        sudo = Fluxion::Executor::FakeSudo.new(passwordless: true)
        result = invoke(["doctor", "-c", path], Fluxion::CLI::Deps.new(sudo: sudo))
        result.stdout.should match(/\[pass\] sudo\s+ready, no password needed/)
      end
    end

    it "says a password will be asked for once, where there is a terminal to ask on" do
      pending! "doctor reports root itself, not sudo" if Fluxion::Host.root?

      with_profile(ONE_COMMAND) do |path|
        sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: true)
        result = invoke(["doctor", "-c", path], Fluxion::CLI::Deps.new(sudo: sudo))
        result.stdout.should match(/\[pass\] sudo\s+apply will ask for your password once/)
        # Reporting is all it does.
        sudo.asked.should eq([:ready])
      end
    end

    it "warns where an apply that needs root could not get it" do
      pending! "doctor reports root itself, not sudo" if Fluxion::Host.root?

      with_profile(ONE_COMMAND) do |path|
        sudo = Fluxion::Executor::FakeSudo.new(passwordless: false, terminal: false, askpass: false)
        result = invoke(["doctor", "-c", path], Fluxion::CLI::Deps.new(sudo: sudo))
        result.stdout.should match(/\[warn\] sudo\s+needs a password, and there is no terminal and no SUDO_ASKPASS/)
        result.stdout.should contain("exit 77")
      end
    end
  end
end

private FOREIGN_PROFILE = <<-YAML
  apiVersion: initkit.io/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: fedora-box
  spec:
    target:
      os:
        distribution: fedora
    phases:
      - name: base
        steps:
          - name: fedora-tools
            kind: dnf-packages
            spec:
              packages: [git]
  YAML

private def cachyos_host : Fluxion::HostFacts
  Fluxion::HostFacts.new(
    distribution: Fluxion::Distribution::Arch,
    family: Fluxion::OsFamily::Arch,
    distribution_id: "cachyos",
    architecture: Fluxion::Architecture::Amd64,
    pretty_name: "CachyOS",
    hostname: "thinkpad",
    gpus: %w[amd],
    chassis: "laptop",
    virtualization: "none",
  )
end

describe "a profile for another distribution" do
  it "is refused by apply before anything runs" do
    # It used to fail one dnf step after another and carry on, because
    # package kinds continue on error.
    runner = Fluxion::Executor::FakeShellRunner.new
    with_state do |store|
      with_profile(FOREIGN_PROFILE) do |path|
        deps = Fluxion::CLI::Deps.new(runner: runner, store: store, host_facts: cachyos_host)
        result = invoke(["apply", "--no-tui", "-c", path], deps)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::ConfigurationError)
        result.stderr.should contain("Refusing to apply: this profile targets fedora but the host is CachyOS (amd64)")
        result.stderr.should contain("fedora-tools (dnf)")
        runner.commands.should be_empty
      end
    end
  end

  it "is still previewed by dry-run, which changes nothing" do
    runner = Fluxion::Executor::FakeShellRunner.new
    with_state do |store|
      with_profile(FOREIGN_PROFILE) do |path|
        deps = Fluxion::CLI::Deps.new(runner: runner, store: store, host_facts: cachyos_host)
        invoke(["dry-run", "--no-tui", "-c", path], deps).exit_code.should eq(Fluxion::CLI::ExitCode::Success)
      end
    end
  end
end

describe Fluxion::CLI::FactsCommand do
  it "prints every value each when matcher would match on this host" do
    result = invoke(["facts"], Fluxion::CLI::Deps.new(host_facts: cachyos_host))

    result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
    result.stdout.should match(/^distribution +cachyos, arch$/m)
    result.stdout.should match(/^gpu +amd$/m)
    result.stdout.should match(/^chassis +laptop$/m)
    result.stdout.should match(/^codename +\(not detected/m)
  end

  it "prints the same facts as JSON" do
    json = JSON.parse(invoke(["facts", "--format", "json"], Fluxion::CLI::Deps.new(host_facts: cachyos_host)).stdout)

    json["distribution"].as_a.map(&.as_s).should eq(%w[cachyos arch])
    json["hostname"].as_a.map(&.as_s).should eq(%w[thinkpad])
    json["codename"].as_a.should be_empty
  end

  it "reports a machine with no display adapter as gpu none" do
    host = Fluxion::HostFacts.new(gpus: [] of String)
    json = JSON.parse(invoke(["facts", "--format", "json"], Fluxion::CLI::Deps.new(host_facts: host)).stdout)

    json["gpu"].as_a.map(&.as_s).should eq(%w[none])
  end
end
