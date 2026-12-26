require "../spec_helper"

# A step executor's contract is the argv it builds and how it reads a result.
# Both are observable through the fake runner, which is why these specs pass on
# a machine with no package manager, no systemd, and no network.

private def registry
  Fluxion::Executor::ExecutorRegistry.default
end

# Erases the concrete step type. Without this, Crystal specialises every
# executor's `commands` for whichever subclass the spec happened to pass, and
# the `.as(...)` inside an unrelated executor becomes a compile error.
private def erase(step : Fluxion::Step) : Fluxion::Step
  ([step] of Fluxion::Step).first
end

private def executor_for(step : Fluxion::Step)
  registry.for(step).not_nil!
end

private def argv_for(raw : Fluxion::Step, key : String? = nil) : Array(Array(String))
  step = erase(raw)
  executor = executor_for(step)
  items = executor.items(step)
  item = key ? items.find! { |candidate| candidate.key == key } : items.first
  executor.commands(step, item).map(&.argv)
end

private def run_item(raw : Fluxion::Step, runner : Fluxion::Executor::FakeShellRunner,
                     key : String? = nil) : Fluxion::StepResult
  step = erase(raw)
  executor = executor_for(step)
  items = executor.items(step)
  item = key ? items.find! { |candidate| candidate.key == key } : items.first
  executor.execute(step, item, runner) { }
end

describe "packages" do
  it "installs one package per invocation" do
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Dnf, ["git", "curl"])
    argv_for(step, "git").should eq([["sudo", "dnf", "install", "-y", "git"]])
    argv_for(step, "curl").should eq([["sudo", "dnf", "install", "-y", "curl"]])
  end

  it "tracks a pre-install action as its own item" do
    # A failed metadata refresh is visible rather than folded into the first
    # package's failure.
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Dnf, ["git"],
      actions: [Fluxion::PackageAction.new("check-update")])

    items = executor_for(step).items(step)
    items.map(&.key).should eq(["action[0]", "git"])
    argv_for(step, "action[0]").should eq([["sudo", "dnf", "check-update"]])
  end

  it "treats dnf check-update's exit 100 as success" do
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Dnf, [] of String,
      actions: [Fluxion::PackageAction.new("check-update")])
    runner = Fluxion::Executor::FakeShellRunner.new.default(Fluxion::ProcessResult.new(100))

    run_item(step, runner, "action[0]").should be_a(Fluxion::StepResult::Success)
  end

  it "gives a pacman transaction hours, and a declared timeout the last word" do
    # One package can be gigabytes; ten minutes killed pacman mid-download.
    pacman = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, %w[texlive git],
      actions: [Fluxion::PackageAction.new("syu")])
    executor = executor_for(pacman)
    items = executor.items(erase(pacman))

    executor.commands(erase(pacman), items[1]).first.timeout.should eq(2.hours)
    executor.commands(erase(pacman), items[0]).first.timeout.should eq(2.hours)
    executor.batch_command(erase(pacman), items[1..]).not_nil!.timeout.should eq(2.hours)

    apt = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[a b c])
    executor.batch_command(erase(apt), executor.items(erase(apt))).not_nil!.timeout.should eq(30.minutes)

    declared = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, %w[a b], timeout: 6.hours)
    executor.commands(erase(declared), executor.items(erase(declared)).first).first.timeout.should eq(6.hours)
    executor.batch_command(erase(declared), executor.items(erase(declared))).not_nil!.timeout.should eq(6.hours)
  end

  it "refreshes, upgrades and installs together when pacman's databases are older than the mirror" do
    stale = "error: failed retrieving file 'tree-2.2.1-1-x86_64.pkg.tar.zst' from mirror : The requested URL returned error: 404\n" \
            "warning: failed to retrieve some files\n"
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -S --needed", 1, stale)
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, ["tree"])
    lines = [] of String

    executor = executor_for(step)
    result = executor.execute(erase(step), executor.items(erase(step)).first, runner) { |line| lines << line }

    result.should be_a(Fluxion::StepResult::Success)
    runner.argv.reject { |argv| argv[1]? == "-Qqn" }.should eq([
      ["sudo", "pacman", "-S", "--needed", "--noconfirm", "tree"],
      ["sudo", "pacman", "-Syu", "--noconfirm", "--needed", "tree"],
    ])
    lines.any?(&.includes?("older than the mirrors")).should be_true
  end

  # Stale databases and an old keyring come together: the machine that was
  # last synchronised months ago is the one whose keyring lacks the new keys.
  it "refreshes the installed keyrings before that upgrade, as system-update does" do
    stale = "warning: failed to retrieve some files\n"
    runner = Fluxion::Executor::FakeShellRunner.new
      .on("pacman -S --needed", 1, stale)
      .on("pacman -Qqn", 1, "archlinux-keyring\ncachyos-keyring\n")
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, ["tree"])

    run_item(step, runner).should be_a(Fluxion::StepResult::Success)

    runner.argv.last(2).should eq([
      ["sudo", "pacman", "-Sy", "--needed", "--noconfirm", "archlinux-keyring", "cachyos-keyring"],
      ["sudo", "pacman", "-Su", "--noconfirm", "--needed", "tree"],
    ])
  end

  it "runs a syu action keyrings first, and previews it that way" do
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, ["tree"],
      actions: [Fluxion::PackageAction.new("syu")])
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -Qqn", 0, "archlinux-keyring\n")

    run_item(step, runner, "action[0]").should be_a(Fluxion::StepResult::Success)

    runner.argv.last(2).should eq([
      ["sudo", "pacman", "-Sy", "--needed", "--noconfirm", "archlinux-keyring"],
      ["sudo", "pacman", "-Su", "--noconfirm"],
    ])
    executor = executor_for(step)
    executor.commands(erase(step), executor.items(erase(step)).first).map(&.argv).should eq([
      ["sudo", "pacman", "-Sy", "--needed", "--noconfirm", "<installed keyring packages>"],
      ["sudo", "pacman", "-Su", "--noconfirm"],
    ])
  end

  # The refresh half of -Syu worked, the upgrade half did not: installing the
  # step's packages now would be against databases newer than the system.
  it "installs nothing after a syu action that failed with upgrades left pending" do
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, ["tree"],
      actions: [Fluxion::PackageAction.new("syu")])
    runner = Fluxion::Executor::FakeShellRunner.new
      .on("pacman -Syu", 1, "error: failed to commit transaction (conflicting files)\n")
      .on("pacman -Qu", 0, "glibc 2.40-1 -> 2.41-1\n")
    executor = executor_for(step)
    action, package = executor.items(erase(step))

    executor.execute(erase(step), action, runner) { }.should be_a(Fluxion::StepResult::Failure)
    refused = executor.execute(erase(step), package, runner) { }.should be_a(Fluxion::StepResult::Failure)

    refused.error_message.should contain("not installing against databases newer than the system")
    runner.ran?("pacman -S --needed").should be_false
    executor.batch_command(erase(step), [package, package]).should be_nil
  end

  it "installs as usual after a syu action that failed before the databases moved" do
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, ["tree"],
      actions: [Fluxion::PackageAction.new("syu")])
    runner = Fluxion::Executor::FakeShellRunner.new
      .on("pacman -Syu", 1, "error: failed to synchronize all databases\n")
      .on("pacman -Qu", 1)
    executor = executor_for(step)
    action, package = executor.items(erase(step))

    executor.execute(erase(step), action, runner) { }.should be_a(Fluxion::StepResult::Failure)
    executor.execute(erase(step), package, runner) { }.should be_a(Fluxion::StepResult::Success)
  end

  it "does not answer any other pacman failure with a system upgrade" do
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman", 1, "error: target not found: nosuch\n")
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Pacman, ["nosuch"])

    result = run_item(step, runner).should be_a(Fluxion::StepResult::Failure)

    result.error_message.should contain("target not found: nosuch")
    runner.argv.size.should eq(1)
  end

  it "does not escalate for an AUR helper" do
    step = Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Paru, ["yay-bin"])
    argv_for(step).first.first.should eq("paru")
  end
end

describe "tool-packages" do
  it "uses each backend's own pin syntax" do
    step = Fluxion::ToolPackagesStep.new("rust", Fluxion::ToolBackend::CargoBinstall,
      [Fluxion::ToolPackage.new("ripgrep", "14.1.0")])
    argv_for(step).should eq([["cargo-binstall", "--no-confirm", "ripgrep@14.1.0"]])
  end

  it "fails with an actionable message when the backend is absent" do
    # Better than twenty command-not-found failures in a row.
    step = Fluxion::ToolPackagesStep.new("rust", Fluxion::ToolBackend::Pipx,
      [Fluxion::ToolPackage.new("black")])
    result = run_item(step, Fluxion::Executor::FakeShellRunner.new)

    result.should be_a(Fluxion::StepResult::Failure)
    result.as(Fluxion::StepResult::Failure).error_message.should contain("pipx is not installed")
  end
end

describe "system-update" do
  it "refreshes then upgrades for apt" do
    step = Fluxion::SystemUpdateStep.new("update", Fluxion::PackageManager::Apt)
    argv_for(step).should eq([
      ["sudo", "apt-get", "update"],
      ["sudo", "apt-get", "upgrade", "-y"],
    ])
  end

  it "uses full-upgrade for a distribution upgrade" do
    step = Fluxion::SystemUpdateStep.new("update", Fluxion::PackageManager::Apt, dist_upgrade: true)
    argv_for(step).last.should eq(["sudo", "apt-get", "full-upgrade", "-y"])
  end

  it "stops at the refresh when only that was asked for" do
    step = Fluxion::SystemUpdateStep.new("update", Fluxion::PackageManager::Zypper, refresh_only: true)
    argv_for(step).should eq([["sudo", "zypper", "--non-interactive", "refresh"]])
  end
end

describe "user-groups" do
  it "adds without removing" do
    step = Fluxion::UserGroupsStep.new("groups", ["docker"], user: "alice")
    argv_for(step).should eq([["sudo", "usermod", "-aG", "docker", "alice"]])
  end

  it "creates the group first when asked" do
    step = Fluxion::UserGroupsStep.new("groups", ["docker"], user: "alice", create_missing: true)
    argv_for(step).first.should eq(["sudo", "groupadd", "-f", "docker"])
  end

  it "refuses a missing group rather than inventing one" do
    # A group that does not exist usually means a typo or an uninstalled
    # package, and creating a real but useless group would hide that.
    step = Fluxion::UserGroupsStep.new("groups", ["docker"], user: "alice")
    runner = Fluxion::Executor::FakeShellRunner.new.on("getent group docker", 2)

    result = run_item(step, runner)
    result.should be_a(Fluxion::StepResult::Failure)
    result.as(Fluxion::StepResult::Failure).error_message.should contain("does not exist")
  end
end

describe "git-config" do
  it "sets one key at a time so drift is reportable per key" do
    step = Fluxion::GitConfigStep.new("identity", {"user.email" => "me@example.test"})
    # --replace-all: a key that had collected several values is otherwise
    # refused by git, on every apply.
    argv_for(step).should eq([["git", "config", "--global", "--replace-all", "user.email", "me@example.test"]])
  end

  it "escalates for system scope" do
    step = Fluxion::GitConfigStep.new("identity", {"user.email" => "a@b.test"},
      scope: Fluxion::GitConfigScope::System)
    argv_for(step).first.first.should eq("sudo")
  end

  it "runs global and system scopes from /, where no repository can interfere" do
    # git looks for a repository even for --global, and dies on a broken one:
    # a worktree whose .git file points nowhere failed every key.
    executor = Fluxion::Executor::GitConfigExecutor.new
    global = Fluxion::GitConfigStep.new("identity", {"user.email" => "a@b.test"})
    local = Fluxion::GitConfigStep.new("identity", {"user.email" => "a@b.test"},
      scope: Fluxion::GitConfigScope::Local)

    executor.commands(global, executor.items(global).first).first.working_dir.should eq("/")
    executor.commands(local, executor.items(local).first).first.working_dir.should be_nil
  end
end

describe "systemd-unit" do
  it "enables and starts" do
    unit = Fluxion::SystemdUnit.new("docker", true, Fluxion::SystemdState::Started)
    step = Fluxion::SystemdUnitStep.new("services", [unit])

    argv_for(step).should eq([
      ["sudo", "systemctl", "enable", "docker.service", "--system"],
      ["sudo", "systemctl", "start", "docker.service", "--system"],
    ])
  end

  it "disables a unit declared enabled: false" do
    # It used to emit nothing for this, so a unit the profile said was off
    # stayed enabled and came back at the next boot.
    unit = Fluxion::SystemdUnit.new("bluetooth", false, Fluxion::SystemdState::Stopped)
    step = Fluxion::SystemdUnitStep.new("services", [unit])

    argv_for(step).should eq([
      ["sudo", "systemctl", "disable", "bluetooth.service", "--system"],
      ["sudo", "systemctl", "stop", "bluetooth.service", "--system"],
    ])
  end

  it "masks instead of enabling, since the two contradict" do
    unit = Fluxion::SystemdUnit.new("sshd", false, Fluxion::SystemdState::Unchanged, true)
    step = Fluxion::SystemdUnitStep.new("services", [unit])

    argv_for(step).should eq([["sudo", "systemctl", "mask", "sshd.service", "--system"]])
  end

  it "lifts a mask only when the profile says masked: false" do
    explicit = Fluxion::SystemdUnitStep.new("services",
      [Fluxion::SystemdUnit.new("sshd", true, Fluxion::SystemdState::Unchanged, false)])
    silent = Fluxion::SystemdUnitStep.new("services", [Fluxion::SystemdUnit.new("sshd")])

    argv_for(explicit).map(&.[2]).should eq(["unmask", "enable"])
    argv_for(silent).map(&.[2]).should eq(["enable"])
  end

  it "does not escalate for the user scope" do
    unit = Fluxion::SystemdUnit.new("syncthing")
    step = Fluxion::SystemdUnitStep.new("services", [unit], scope: Fluxion::SystemdScope::User)
    argv_for(step).first.first.should eq("systemctl")
  end

  it "keeps the verb readable in a preview of a user unit" do
    # The redactor masks the word after `--user`, curl's credential flag, so
    # the scope has to come after the verb and the unit.
    unit = Fluxion::SystemdUnit.new("syncthing")
    step = Fluxion::SystemdUnitStep.new("services", [unit], scope: Fluxion::SystemdScope::User)
    executor = Fluxion::Executor::SystemdUnitExecutor.new

    executor.commands(step, executor.items(step).first).first.preview
      .should eq(["systemctl", "enable", "syncthing.service", "--user"])
  end

  it "skips rather than fails where systemctl is absent" do
    unit = Fluxion::SystemdUnit.new("docker")
    step = Fluxion::SystemdUnitStep.new("services", [unit])

    result = run_item(step, Fluxion::Executor::FakeShellRunner.new)
    result.should be_a(Fluxion::StepResult::Skipped)
  end

  describe "where systemd is installed but not running" do
    # A container, a chroot, an image build: `enable` is only symlinks and
    # still works, `start` can only fail with "System has not been booted".
    it "enables, and reports the start it could not do as skipped" do
      Fluxion::Executor::SystemdManager.assumed = false
      unit = Fluxion::SystemdUnit.new("docker", true, Fluxion::SystemdState::Started)
      step = Fluxion::SystemdUnitStep.new("services", [unit])
      runner = Fluxion::Executor::FakeShellRunner.new.available("systemctl")

      result = run_item(step, runner)

      runner.argv.should eq([["sudo", "systemctl", "enable", "docker.service", "--system"]])
      skipped = result.as(Fluxion::StepResult::Skipped)
      skipped.reason.should eq("enabled, but not started: systemd is not running here")
      # The unit is not running, so the summary must not count it as in place.
      skipped.in_place?.should be_false
    end

    it "is simply done when only enablement was asked for" do
      Fluxion::Executor::SystemdManager.assumed = false
      step = Fluxion::SystemdUnitStep.new("services", [Fluxion::SystemdUnit.new("docker")])
      runner = Fluxion::Executor::FakeShellRunner.new.available("systemctl")

      run_item(step, runner).should be_a(Fluxion::StepResult::Success)
    end

    it "still fails when the enable itself fails" do
      Fluxion::Executor::SystemdManager.assumed = false
      unit = Fluxion::SystemdUnit.new("docker", true, Fluxion::SystemdState::Started)
      step = Fluxion::SystemdUnitStep.new("services", [unit])
      runner = Fluxion::Executor::FakeShellRunner.new.available("systemctl").on("enable", 1, "no such unit")

      run_item(step, runner).should be_a(Fluxion::StepResult::Failure)
    end
  end
end

describe "system-setting" do
  it "probes and sets each setting individually" do
    step = Fluxion::SystemSettingStep.new("clock", ntp: true, timezone: "Europe/Warsaw",
      locale: {"LANG" => "en_US.UTF-8"})

    argv_for(step, "ntp").should eq([["sudo", "timedatectl", "set-ntp", "true"]])
    argv_for(step, "timezone").should eq([["sudo", "timedatectl", "set-timezone", "Europe/Warsaw"]])
    argv_for(step, "locale:LANG").should eq([["sudo", "localectl", "set-locale", "LANG=en_US.UTF-8"]])
  end

  it "skips, with the reason, where systemd is not running" do
    # timedatectl is a D-Bus client; in a container it can only fail the phase.
    Fluxion::Executor::SystemdManager.assumed = false
    step = Fluxion::SystemSettingStep.new("clock", timezone: "Europe/Warsaw")
    runner = Fluxion::Executor::FakeShellRunner.new

    result = run_item(step, runner, "timezone")

    result.as(Fluxion::StepResult::Skipped).reason
      .should eq("systemd is not running here, so timezone cannot be set")
    runner.commands.should be_empty
  end
end

describe "shell-command" do
  it "keeps a shell string and a direct argv distinct" do
    step = Fluxion::ShellCommandStep.new("setup", [
      Fluxion::ShellCommandItem.new(name: "a", shell_command: "echo hi"),
      Fluxion::ShellCommandItem.new(name: "b", argv: ["git", "status"]),
    ])

    argv_for(step, "a").should eq([["/bin/bash", "-lc", "echo hi"]])
    argv_for(step, "b").should eq([["git", "status"]])
  end

  it "skips when the creates path already exists" do
    existing = File.tempname("fluxion-creates")
    File.write(existing, "")

    begin
      step = Fluxion::ShellCommandStep.new("setup", [
        Fluxion::ShellCommandItem.new(name: "a", shell_command: "true", creates: existing),
      ])
      runner = Fluxion::Executor::FakeShellRunner.new

      run_item(step, runner).should be_a(Fluxion::StepResult::Skipped)
      runner.commands.should be_empty
    ensure
      File.delete(existing)
    end
  end

  it "skips when the unless guard succeeds" do
    step = Fluxion::ShellCommandStep.new("setup", [
      Fluxion::ShellCommandItem.new(name: "a", shell_command: "install", unless_command: "already"),
    ])
    runner = Fluxion::Executor::FakeShellRunner.new.on("already", 0)

    run_item(step, runner).should be_a(Fluxion::StepResult::Skipped)
    runner.ran?("-lc install").should be_false
  end

  it "runs when the unless guard fails" do
    step = Fluxion::ShellCommandStep.new("setup", [
      Fluxion::ShellCommandItem.new(name: "a", shell_command: "install", unless_command: "already"),
    ])
    runner = Fluxion::Executor::FakeShellRunner.new.on("already", 1)

    run_item(step, runner).should be_a(Fluxion::StepResult::Success)
    runner.ran?("install").should be_true
  end

  it "honours a non-zero allowed exit code" do
    step = Fluxion::ShellCommandStep.new("setup", [
      Fluxion::ShellCommandItem.new(name: "a", shell_command: "check", allowed_exit_codes: [0, 2]),
    ])
    runner = Fluxion::Executor::FakeShellRunner.new.default(Fluxion::ProcessResult.new(2))

    run_item(step, runner).should be_a(Fluxion::StepResult::Success)
  end
end

describe "assert" do
  it "reports the configured message rather than the command output" do
    # The message is written for someone who has to go fix the machine.
    step = Fluxion::AssertStep.new("secure-boot", "mokutil --sb-state | grep -qi disabled",
      "Disable Secure Boot before installing this graphics stack.")
    runner = Fluxion::Executor::FakeShellRunner.new.default(Fluxion::ProcessResult.new(1, "no match"))

    result = run_item(step, runner)
    result.as(Fluxion::StepResult::Failure).error_message
      .should eq("Disable Secure Boot before installing this graphics stack.")
  end
end

describe "manual" do
  it "fails with its message when there is no probe" do
    # Without one there is no way to know the human did the thing.
    step = Fluxion::ManualStep.new("login", "Run gh auth login, then continue.")
    result = run_item(step, Fluxion::Executor::FakeShellRunner.new)

    result.as(Fluxion::StepResult::Failure).error_message.should contain("gh auth login")
  end

  it "succeeds once the probe passes" do
    step = Fluxion::ManualStep.new("login", "Run gh auth login.", probe_command: "gh auth status")
    runner = Fluxion::Executor::FakeShellRunner.new.on("gh auth status", 0)

    run_item(step, runner).should be_a(Fluxion::StepResult::Success)
  end
end

describe "flatpak" do
  it "installs from the declared remote" do
    step = Fluxion::FlatpakStep.new("apps", ["com.spotify.Client"], "flathub")
    argv_for(step).should eq([["sudo", "flatpak", "install", "--system", "--noninteractive", "-y",
                               "flathub", "com.spotify.Client"]])
  end
end

describe "sdkman" do
  it "goes through a shell that sources SDKMAN, since it has no argv interface" do
    step = Fluxion::SdkmanPackagesStep.new("sdks",
      [Fluxion::SdkmanCandidate.new("java", "21.0.2-tem")])

    argv = argv_for(step).first
    argv[0, 2].should eq(["/bin/bash", "-c"])
    argv[2].should contain("sdkman-init.sh")
    argv[2].should contain(%(sdk install "$@"))
  end

  it "passes the candidate and version as arguments, never as script text" do
    # The script is a constant; nothing from the profile is spliced into it.
    pinned = Fluxion::SdkmanPackagesStep.new("sdks", [Fluxion::SdkmanCandidate.new("java", "21.0.2-tem")])
    unpinned = Fluxion::SdkmanPackagesStep.new("sdks", [Fluxion::SdkmanCandidate.new("maven")])

    argv_for(pinned).first[3..].should eq(["sdk-install", "java", "21.0.2-tem"])
    argv_for(unpinned).first[3..].should eq(["sdk-install", "maven"])
    argv_for(pinned).first[2].should eq(argv_for(unpinned).first[2])
  end

  it "answers SDKMAN's own questions, because nobody else will" do
    # Installing a second version asks whether to make it the default, and
    # stdin is closed.
    script = argv_for(Fluxion::SdkmanPackagesStep.new("sdks", [Fluxion::SdkmanCandidate.new("java")])).first[2]
    script.should contain("sdkman_auto_answer=true")
    script.index!("sdkman_auto_answer=true").should be > script.index!("source")
  end

  it "says SDKMAN is missing rather than failing on an unknown command" do
    script = argv_for(Fluxion::SdkmanPackagesStep.new("sdks", [Fluxion::SdkmanCandidate.new("java")])).first[2]
    script.should contain("SDKMAN is not installed")
  end
end

describe "default-shell" do
  it "refuses a shell that is not executable" do
    # Setting a login shell that does not exist locks the user out of their
    # own account.
    step = Fluxion::DefaultShellStep.new("zsh", "/definitely/missing/zsh")
    result = run_item(step, Fluxion::Executor::FakeShellRunner.new)

    result.as(Fluxion::StepResult::Failure).error_message.should contain("not an executable file")
  end

  it "uses chsh for the target user" do
    step = Fluxion::DefaultShellStep.new("sh", "/bin/sh")
    argv_for(step).first[0, 4].should eq(["sudo", "chsh", "-s", "/bin/sh"])
  end
end

describe "shell-reload" do
  it "reports success explicitly rather than just exiting" do
    # A shell whose rc file swallows errors would otherwise look fine.
    step = Fluxion::ShellReloadStep.new("reload", Fluxion::ShellKind::Zsh)
    argv = argv_for(step).first

    argv[0, 4].should eq(["zsh", "--login", "-i", "-c"])
    argv.last.should contain("Shell environment OK")
  end

  it "points at the rc file when the shell fails to start" do
    step = Fluxion::ShellReloadStep.new("reload", Fluxion::ShellKind::Zsh)
    runner = Fluxion::Executor::FakeShellRunner.new.default(Fluxion::ProcessResult.new(1, "parse error"))

    result = run_item(step, runner)
    result.as(Fluxion::StepResult::Failure).error_message.should contain(".zshrc")
  end
end

describe Fluxion::Executor::PacmanUpgrades do
  it "refuses nothing until an upgrade has failed" do
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -Qu", 0, "glibc 2.40-1 -> 2.41-1\n")

    Fluxion::Executor::PacmanUpgrades.new.refusal(runner).should be_nil
    runner.argv.should be_empty
  end

  it "does not count a package the user holds back" do
    upgrades = Fluxion::Executor::PacmanUpgrades.new
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -Qu", 0, "linux 6.12.1-1 -> 6.12.4-1 [ignored]\n")

    upgrades.failed(runner)

    upgrades.standing?.should be_false
  end

  it "stands down once the upgrade has gone through" do
    upgrades = Fluxion::Executor::PacmanUpgrades.new
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -Qu", 0, "glibc 2.40-1 -> 2.41-1\n")
    upgrades.failed(runner)
    upgrades.refusal(runner).should_not be_nil

    runner.on("pacman -Qu", 1)

    upgrades.refusal(runner).should be_nil
    upgrades.standing?.should be_false
  end

  it "names only the keyrings a configured repository still carries" do
    # One installed from a file is no target `pacman -S` can find.
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -Qqn", 1, "archlinux-keyring\nerror: package 'chaotic-keyring' was not found\n")

    Fluxion::Executor::PacmanUpgrade.for_host(runner, 1.hour).map(&.argv).should eq([
      ["sudo", "pacman", "-Sy", "--needed", "--noconfirm", "archlinux-keyring"],
      ["sudo", "pacman", "-Su", "--noconfirm"],
    ])
    runner.argv.first.first(2).should eq(["pacman", "-Qqn"])
  end
end

describe "system-update on pacman" do
  it "brings the installed keyrings up to date before upgrading anything else" do
    # On a system left alone for months the new packages are signed with keys
    # the installed keyring lacks, and a plain -Syu stops at the signatures.
    runner = Fluxion::Executor::FakeShellRunner.new
      .on("pacman -Qq", 1, "archlinux-keyring\ncachyos-keyring\nerror: package 'chaotic-keyring' was not found\n")
    step = Fluxion::SystemUpdateStep.new("update", Fluxion::PackageManager::Pacman)

    run_item(step, runner).should be_a(Fluxion::StepResult::Success)

    runner.argv[1..].should eq([
      ["sudo", "pacman", "-Sy", "--needed", "--noconfirm", "archlinux-keyring", "cachyos-keyring"],
      ["sudo", "pacman", "-Su", "--noconfirm"],
    ])
  end

  it "does not upgrade after a keyring refresh that failed" do
    runner = Fluxion::Executor::FakeShellRunner.new
      .on("pacman -Qq", 0, "archlinux-keyring\n")
      .on("pacman -Sy", 1, "error: failed to synchronize all databases\n")
    step = Fluxion::SystemUpdateStep.new("update", Fluxion::PackageManager::Pacman)

    run_item(step, runner).should be_a(Fluxion::StepResult::Failure)
    runner.ran?("pacman -Su").should be_false
  end

  it "falls back to one -Syu on a host with no keyring package" do
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -Qq", 1, "error: package 'archlinux-keyring' was not found\n")
    step = Fluxion::SystemUpdateStep.new("update", Fluxion::PackageManager::Pacman)

    run_item(step, runner)

    runner.argv.last.should eq(["sudo", "pacman", "-Syu", "--noconfirm"])
  end

  it "previews the same two commands without asking the host" do
    step = Fluxion::SystemUpdateStep.new("update", Fluxion::PackageManager::Pacman)

    argv_for(step).should eq([
      ["sudo", "pacman", "-Sy", "--needed", "--noconfirm", "<installed keyring packages>"],
      ["sudo", "pacman", "-Su", "--noconfirm"],
    ])
  end

  it "runs on every apply, whatever state says" do
    Fluxion::SystemUpdateStep.new("update", Fluxion::PackageManager::Pacman).repeats_every_apply?.should be_true
  end
end

# pacman's local database, with one entry per package: name, version and
# whether it is held as a dependency.
private def with_pacman_database(entries : Array({String, String, Bool}), & : String ->)
  directory = File.tempname("fluxion-pacman-local")
  entries.each do |name, version, dependency|
    Dir.mkdir_p(File.join(directory, "#{name}-#{version}"))
    reason = dependency ? "%REASON%\n1\n\n" : ""
    File.write(File.join(directory, "#{name}-#{version}", "desc"), "%NAME%\n#{name}\n\n%VERSION%\n#{version}\n\n#{reason}")
  end
  begin
    yield directory
  ensure
    FileUtils.rm_rf(directory)
  end
end

# A package the profile declares that arrived as somebody's dependency is an
# orphan-to-be: `pacman -Rns` of the package that needed it takes it along.
describe "a declared pacman package that is installed as a dependency" do
  entries = [{"libfoo", "1.2-3", true}, {"libfoo-utils", "1.2-3", false}, {"git", "2.45.2-1", false}]

  it "is told apart by name, from pacman's own record" do
    with_pacman_database(entries) do |database|
      reason = Fluxion::Executor::PacmanInstallReason
      reason.dependency?("libfoo", database).should be_true
      # Not by prefix: libfoo-utils-1.2-3 is another package.
      reason.dependency?("libfoo-utils", database).should be_false
      reason.dependency?("git", database).should be_false
      reason.dependency?("absent", database).should be_false
      reason.dependency?("libfoo", "/nonexistent/pacman/local").should be_false
    end
  end

  it "reads as drift to the probe, with the reason" do
    with_pacman_database(entries) do |database|
      runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q libfoo", 0, "libfoo 1.2-3\n")
      step = Fluxion::PackagesStep.new("base", Fluxion::PackageManager::Pacman, ["libfoo", "extra/git"])
      probe = Fluxion::Executor::PackageProbe.new(database)
      statuses = Fluxion::Executor::PackagesExecutor.new.items(step).map { |item| probe.probe(item, runner) }

      statuses[0].to_s.should contain("installed as a dependency")
      statuses[1].should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    end
  end

  it "is marked as explicitly installed instead of being installed again" do
    with_pacman_database(entries) do |database|
      step = Fluxion::PackagesStep.new("base", Fluxion::PackageManager::Pacman, ["extra/libfoo", "tree"])
      executor = Fluxion::Executor::PackagesExecutor.new(Fluxion::Executor::PacmanUpgrades.new, database)
      held, missing = executor.items(step)
      runner = Fluxion::Executor::FakeShellRunner.new

      # Not part of the one-transaction install, and previewed as what it is.
      executor.batches?(step, held).should be_false
      executor.batches?(step, missing).should be_true
      executor.commands(step, held).map(&.argv).should eq([["sudo", "pacman", "-D", "--asexplicit", "libfoo"]])

      executor.execute(step, held, runner) { }.should be_a(Fluxion::StepResult::Success)
      runner.argv.should eq([["sudo", "pacman", "-D", "--asexplicit", "libfoo"]])
    end
  end
end
