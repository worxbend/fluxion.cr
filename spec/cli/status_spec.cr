require "../spec_helper"

# `status`, `diff` and `explain` are three views of one computation, so these
# specs drive the commands end to end with an injected runner and store — the
# same approach as `spec/cli/deps_spec.cr` — rather than assembling a report by
# hand and testing something the user never sees.
private record Invocation, exit_code : Fluxion::CLI::ExitCode, stdout : String, stderr : String do
  def json : JSON::Any
    JSON.parse(stdout)
  end
end

private def invoke(arguments : Array(String), deps : Fluxion::CLI::Deps) : Invocation
  output = IO::Memory.new
  errors = IO::Memory.new
  code = Fluxion::CLI::Style.with_color(false) do
    Fluxion::CLI::App.new(Fluxion::CLI::GlobalOptions.new, output, errors, deps).run(arguments)
  end
  Invocation.new(code, output.to_s, errors.to_s)
end

private def with_state(& : Fluxion::State::Store -> T) : T forall T
  directory = File.tempname("fluxion-status-state")
  begin
    yield Fluxion::State::Store.new(directory)
  ensure
    FileUtils.rm_rf(directory)
  end
end

# A profile whose Flatpak remote is declared under `spec.sources`, which is
# where every shipped example declares one. Source setups are not part of any
# phase, so a report built from the phases alone cannot see this remote.
private SOURCED_PROFILE = <<-YAML
  apiVersion: initkit.io/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: sourced
  spec:
    target:
      os:
        distribution: fedora
    sources:
      flatpak:
        - name: flathub
          kind: flatpak-remote
          spec:
            remote: flathub
            url: https://flathub.org/repo/flathub.flatpakrepo
            system: true
            checksum:
              algorithm: sha256
              value: 3371dd250e61d9e1633630073fefda153cd4426f72f4afa0c3373ae2e8fea03a
    phases:
      - name: desktop
        steps:
          - name: apps
            kind: flatpak-packages
            spec:
              apps: [com.spotify.Client]
  YAML

# A runner on which flatpak exists and reports flathub as a configured remote,
# so the remote probes as installed and the application probes as missing.
private def flatpak_runner : Fluxion::Executor::FakeShellRunner
  Fluxion::Executor::FakeShellRunner.new
    .available("flatpak")
    .on("flatpak remotes", 0, "flathub\n")
end

# Records the remote as a previous run would have, which is what turned it into
# a phantom "no longer declared" entry while the report ignored `spec.sources`.
private def record_flathub(store : Fluxion::State::Store) : Nil
  # State is kept under the profile's own `metadata.name`.
  document = store.load("sourced")
  document.record(Fluxion::State::ItemRecord.new(
    profile: "sourced", step: "flathub", item_key: "flathub",
    item_type: "flatpak_remote", completed_at: Time.utc))
  store.save(document)
end

# Two guards, the second depending on the first, as a post-install check
# profile writes them. An assert has no footprint a typed probe could find: the
# check itself is the only way to know whether it holds.
private ASSERT_PROFILE = <<-YAML
  apiVersion: initkit.io/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: guards
  spec:
    target:
      os:
        distribution: ubuntu
    phases:
      - name: host-check
        steps:
          - name: host-ok
            kind: assert
            spec:
              command: "test -e /srv/ok"
              message: "This profile targets a host with /srv/ok"
      - name: verify-docker-group
        dependsOn: [host-check]
        steps:
          - name: in-docker-group
            kind: assert
            spec:
              command: "id -nG | grep -qw docker"
              message: "Log out and back in to join the docker group"
              workingDir: /tmp
  YAML

# A host on which the first guard holds and the second does not.
private def guard_runner : Fluxion::Executor::FakeShellRunner
  Fluxion::Executor::FakeShellRunner.new.on("grep -qw docker", 1)
end

describe Fluxion::CLI::StatusCommand do
  it "reports a source setup the profile still declares" do
    with_state do |store|
      record_flathub(store)
      deps = Fluxion::CLI::Deps.new(runner: flatpak_runner, store: store)

      ProfileHelpers.with_profile(SOURCED_PROFILE) do |path|
        items = invoke(["status", "--format", "json", "-c", path], deps).json["items"].as_a

        remote = items.find { |item| item["key"].as_s == "flathub" }.should_not be_nil
        remote["type"].as_s.should eq("flatpak_remote")
        remote["status"].as_s.should eq("installed")
        # The state record belongs to a remote `spec.sources` still declares,
        # so inviting the user to forget it would be wrong.
        items.map(&.["status"].as_s).should_not contain("state-only")
      end
    end
  end

  it "counts a source setup among the items it reports" do
    with_state do |store|
      deps = Fluxion::CLI::Deps.new(runner: flatpak_runner, store: store)

      ProfileHelpers.with_profile(SOURCED_PROFILE) do |path|
        summary = invoke(["status", "--format", "json", "-c", path], deps).json["summary"]

        # One remote plus the one application the phase declares.
        summary["total"].as_i.should eq(2)
        summary["installed"].as_i.should eq(1)
      end
    end
  end

  it "reports a state file another account can write instead of ignoring it" do
    with_state do |store|
      record_flathub(store)
      # A state file a second account can write could make Fluxion skip work
      # that was never done, which is why the store refuses to read one.
      File.chmod(store.path("sourced"), 0o666)
      deps = Fluxion::CLI::Deps.new(runner: flatpak_runner, store: store)

      ProfileHelpers.with_profile(SOURCED_PROFILE) do |path|
        result = invoke(["status", "-c", path], deps)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
        result.stderr.should contain("writable by another account")
      end
    end
  end

  it "omits the listing from --summary JSON rather than emitting an empty one" do
    with_state do |store|
      deps = Fluxion::CLI::Deps.new(runner: flatpak_runner, store: store)

      ProfileHelpers.with_profile(SOURCED_PROFILE) do |path|
        json = invoke(["status", "--summary", "--format", "json", "-c", path], deps).json

        json["summary"]["total"].as_i.should eq(2)
        # An empty `items` beside a summary counting two of them is a document
        # that contradicts itself.
        json.as_h.has_key?("items").should be_false
      end
    end
  end

  describe "an assert" do
    it "lists only the assert whose check fails under --failed" do
      with_state do |store|
        deps = Fluxion::CLI::Deps.new(runner: guard_runner, store: store)

        ProfileHelpers.with_profile(ASSERT_PROFILE) do |path|
          items = invoke(["status", "--failed", "--format", "json", "-c", path], deps).json["items"].as_a

          # The guard that holds is not a failure, and listing it beside the
          # one that is would leave the reader unable to tell which to fix.
          items.map(&.["key"].as_s).should eq(["in-docker-group"])
          items.first["status"].as_s.should eq("missing")
          # The profile's message says how to fix the machine; it is the one
          # thing worth printing next to a failed guard.
          items.first["detail"].as_s.should contain("Log out and back in to join the docker group")
        end
      end
    end

    it "reports an assert that holds as installed, not as unknown" do
      with_state do |store|
        deps = Fluxion::CLI::Deps.new(runner: guard_runner, store: store)

        ProfileHelpers.with_profile(ASSERT_PROFILE) do |path|
          json = invoke(["status", "--format", "json", "-c", path], deps).json

          held = json["items"].as_a.find! { |item| item["key"].as_s == "host-ok" }
          held["status"].as_s.should eq("installed")
          json["summary"]["unknown"].as_i.should eq(0)
          json["summary"]["missing"].as_i.should eq(1)
        end
      end
    end

    it "runs the check with the shell and working directory apply uses" do
      with_state do |store|
        runner = guard_runner
        deps = Fluxion::CLI::Deps.new(runner: runner, store: store)

        ProfileHelpers.with_profile(ASSERT_PROFILE) do |path|
          invoke(["status", "-c", path], deps)

          runner.ran?("/bin/bash -lc test -e /srv/ok").should be_true
          command = runner.commands.find! { |candidate| candidate.argv.join(' ').includes?("grep -qw docker") }
          command.working_dir.should eq("/tmp")
        end
      end
    end

    it "reports an assert whose check does not finish as unknown" do
      with_state do |store|
        # A check that ran out of time has not said the guard fails, and
        # reporting it as failing would send the user to fix the wrong thing.
        runner = Fluxion::Executor::FakeShellRunner.new
          .on("grep -qw docker", Fluxion::ProcessResult.new(
            Fluxion::Executor::SystemShellRunner::TIMEOUT_EXIT_CODE, "", "Process timed out after 00:01:00"))
        deps = Fluxion::CLI::Deps.new(runner: runner, store: store)

        ProfileHelpers.with_profile(ASSERT_PROFILE) do |path|
          items = invoke(["status", "--format", "json", "-c", path], deps).json["items"].as_a

          timed_out = items.find! { |item| item["key"].as_s == "in-docker-group" }
          timed_out["status"].as_s.should eq("unknown")
        end
      end
    end
  end
end

describe Fluxion::CLI::DiffCommand do
  it "shows a source setup the host is missing" do
    with_state do |store|
      # No remote configured on this host, so the source setup is work `apply`
      # would do — and `diff` exists to say so before it happens.
      runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
      deps = Fluxion::CLI::Deps.new(runner: runner, store: store)

      ProfileHelpers.with_profile(SOURCED_PROFILE) do |path|
        result = invoke(["diff", "-c", path], deps)

        result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
        result.stdout.should contain("flathub")
      end
    end
  end
end

# A step whose probe is satisfied by what an older version of it left behind:
# the probe sees the tool, not which command installed it.
private def tool_profile(command : String) : String
  ProfileHelpers.manifest(<<-STEPS, distribution: "arch")
    - name: tool
      kind: commands
      spec:
        probeCommand: "test -e /opt/tool"
        commands:
          - name: install
            run: "#{command}"
    STEPS
end

describe "an item whose declared content changed since it was applied" do
  it "is reported as pending by status, diff and plan, as apply would run it" do
    with_state do |store|
      # Every command succeeds, so the probe finds the tool.
      deps = CliHelpers.offline_deps(Fluxion::Executor::FakeShellRunner.new, store: store)

      ProfileHelpers.with_profile(tool_profile("install-tool --version 1")) do |path|
        CliHelpers.run(["apply", "--no-tui", "-c", path], deps).exit_code.success?.should be_true
        CliHelpers.run(["diff", "-c", path, "--exit-code"], deps).exit_code.success?.should be_true
      end

      ProfileHelpers.with_profile(tool_profile("install-tool --version 2")) do |path|
        # What apply is going to do: the probe is not asked, the item runs.
        CliHelpers.run(["dry-run", "-c", path], deps).stdout.should contain("Summary: 1 would run")

        diff = CliHelpers.run(["diff", "-c", path, "--exit-code", "--format", "json"], deps)
        diff.exit_code.should eq(Fluxion::CLI::ExitCode::ChangesPending)
        diff.json["inSync"].as_bool.should be_false
        diff.json["changes"].as_a.map { |change| {change["key"].as_s, change["status"].as_s, change["detail"].as_s} }
          .should eq([{"install", "missing", "declared content changed since it was applied"}])

        CliHelpers.run(["status", "-c", path, "--exit-code"], deps).exit_code.should eq(Fluxion::CLI::ExitCode::ChangesPending)
        CliHelpers.run(["plan", "-c", path], deps).stdout.should contain("Plan: 1 to run")
      end
    end
  end

  # State records each item under its own digest, so that is what a report
  # has to compare: against the step's, every item of a list read as changed.
  it "leaves the item beside an edited one alone" do
    pair = ->(second : String) do
      ProfileHelpers.manifest(<<-STEPS, distribution: "arch")
        - name: setup
          kind: commands
          spec:
            commands:
              - name: first
                run: "register first"
              - name: second
                run: "#{second}"
        STEPS
    end

    with_state do |store|
      deps = CliHelpers.offline_deps(Fluxion::Executor::FakeShellRunner.new, store: store)

      ProfileHelpers.with_profile(pair.call("register second")) do |path|
        CliHelpers.run(["apply", "--no-tui", "-c", path], deps).exit_code.success?.should be_true
        CliHelpers.run(["diff", "-c", path, "--exit-code"], deps).exit_code.success?.should be_true
      end

      ProfileHelpers.with_profile(pair.call("register second --again")) do |path|
        diff = CliHelpers.run(["diff", "-c", path, "--exit-code", "--format", "json"], deps)
        diff.exit_code.should eq(Fluxion::CLI::ExitCode::ChangesPending)
        diff.json["changes"].as_a.map(&.["key"].as_s).should eq(["second"])
      end
    end
  end
end

describe "the words status and diff use" do
  removal = ProfileHelpers.manifest(<<-STEPS, distribution: "arch")
    - name: gone
      kind: pacman-packages
      spec:
        state: absent
        packages: [tree]
    - name: host-ok
      kind: assert
      spec:
        command: "test -e /srv/ok"
        message: "needs /srv/ok"
    - name: tools
      kind: pacman-packages
      spec:
        packages: [bc]
    STEPS

  it "does not list a package to remove, or a failing check, as something to install" do
    with_state do |store|
      # tree is installed, bc is not, and the check fails.
      runner = Fluxion::Executor::FakeShellRunner.new.available("pacman")
        .on("pacman -Q tree", 0, "tree 2.2.1-1\n").on("pacman -Q", 1).on("test -e /srv/ok", 1)
      deps = CliHelpers.offline_deps(runner, store: store)

      ProfileHelpers.with_profile(removal) do |path|
        diff = CliHelpers.run(["diff", "-c", path], deps).stdout
        diff.should contain("Would remove:\n  * remove tree (package_removal): still installed")
        diff.should contain("Failing checks:\n  * host-ok (assert): check fails: needs /srv/ok")
        diff.should contain("Would apply:\n  * bc (package)")
        diff.should_not contain("Would install")

        status = CliHelpers.run(["status", "-c", path], deps).stdout
        status.should match(/gone\/remove tree +to remove +still installed/)
        status.should match(/host-ok\/host-ok +failing +check fails/)
        status.should match(/tools\/bc +missing/)
      end
    end
  end

  it "says the host is in sync, and what can be done, when only a forgotten record is left" do
    with_state do |store|
      document = store.load("spec")
      document.record(Fluxion::State::ItemRecord.new(
        profile: "spec", step: "tools", item_key: "htop", item_type: "package", completed_at: Time.utc))
      store.save(document)
      present = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q", 0, "bc 1.08-1\n")
      deps = CliHelpers.offline_deps(present, store: store)
      profile = ProfileHelpers.manifest("- name: tools\n  kind: pacman-packages\n  spec:\n    packages: [bc]", distribution: "arch")

      ProfileHelpers.with_profile(profile) do |path|
        diff = CliHelpers.run(["diff", "-c", path, "--exit-code", "--profile", "spec"], deps)
        diff.exit_code.success?.should be_true
        diff.stdout.should contain("Only in state:\n  * htop (package)")
        diff.stdout.should contain("Nothing to apply: the host matches the profile.")
        diff.stdout.should contain("state: absent")
        diff.stdout.should contain("fluxion state forget --item KEY")

        CliHelpers.run(["status", "-c", path, "--profile", "spec"], deps).stdout.should contain("fluxion state forget --item KEY")
      end
    end
  end
end
