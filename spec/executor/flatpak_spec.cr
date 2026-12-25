require "../spec_helper"

# The argv level of the flatpak kinds. e2e/scenarios/flatpak-* run these
# against a real flatpak in both installations; what a container cannot show —
# a polkit prompt on a desktop session — is the reason for the sudo here.

private CHECKSUM = Fluxion::Checksum.new(Fluxion::ChecksumAlgorithm::Sha256, "a" * 64)

private def erase(step : Fluxion::Step) : Fluxion::Step
  ([step] of Fluxion::Step).first
end

private def commands_for(raw : Fluxion::Step) : Array(Fluxion::Executor::Command)
  step = erase(raw)
  executor = Fluxion::Executor::ExecutorRegistry.default.for(step).not_nil!
  executor.commands(step, executor.items(step).first)
end

private def execute(raw : Fluxion::Step, runner : Fluxion::Executor::FakeShellRunner) : Fluxion::StepResult
  step = erase(raw)
  executor = Fluxion::Executor::ExecutorRegistry.default.for(step).not_nil!
  executor.execute(step, executor.items(step).first, runner) { }
end

private def apps(scope : Fluxion::FlatpakScope, *ids : String) : Fluxion::FlatpakStep
  Fluxion::FlatpakStep.new("apps", ids.to_a, "flathub", scope: scope)
end

private def item_of(step : Fluxion::Step) : Fluxion::StepItem
  Fluxion::StepItem.new(step.name, step.items.first.key, step.item_type, step: step)
end

describe Fluxion::Executor::FlatpakExecutor do
  it "installs for the user without privilege" do
    commands_for(apps(Fluxion::FlatpakScope::User, "org.gimp.GIMP")).map(&.argv).should eq(
      [["flatpak", "install", "--user", "--noninteractive", "-y", "flathub", "org.gimp.GIMP"]])
  end

  it "installs system-wide through sudo rather than polkit" do
    commands_for(apps(Fluxion::FlatpakScope::System, "org.gimp.GIMP")).map(&.argv).should eq(
      [["sudo", "flatpak", "install", "--system", "--noninteractive", "-y", "flathub", "org.gimp.GIMP"]])
  end

  it "defaults to the system installation, as flatpak does" do
    Fluxion::FlatpakStep.new("apps", ["org.gimp.GIMP"]).scope.should eq(Fluxion::FlatpakScope::System)
  end

  it "gives one application an hour unless the profile says otherwise" do
    commands_for(apps(Fluxion::FlatpakScope::User, "org.gimp.GIMP")).first.timeout.should eq(1.hour)

    slow = Fluxion::FlatpakStep.new("apps", ["org.gimp.GIMP"], timeout: 3.hours)
    commands_for(slow).first.timeout.should eq(3.hours)
  end

  it "says how to get flatpak when it is not installed, and runs nothing" do
    runner = Fluxion::Executor::FakeShellRunner.new

    result = execute(apps(Fluxion::FlatpakScope::User, "org.gimp.GIMP"), runner).as(Fluxion::StepResult::Failure)

    result.exit_code.should eq(127)
    result.error_message.should contain("flatpak is not on PATH; install it in an earlier step")
    runner.argv.should be_empty
  end

  it "changes the phase fingerprint when the scope changes, but not for a profile that never set one" do
    user = apps(Fluxion::FlatpakScope::User, "org.gimp.GIMP")
    system = apps(Fluxion::FlatpakScope::System, "org.gimp.GIMP")

    user.items.first.fingerprint_tag.should_not eq(system.items.first.fingerprint_tag)
    system.items.first.fingerprint_tag.should eq("flatpak")
  end
end

describe Fluxion::Executor::FlatpakRemoteExecutor do
  it "previews a user remote without privilege" do
    step = Fluxion::FlatpakRemoteStep.new("flathub", "flathub", "https://flathub.org/repo/flathub.flatpakrepo",
      CHECKSUM, scope: Fluxion::FlatpakScope::User)

    commands_for(step).first.argv.last(6).should eq(
      ["flatpak", "remote-add", "--user", "--if-not-exists", "flathub", "<verified descriptor>"])
  end

  it "previews a system remote through sudo" do
    step = Fluxion::FlatpakRemoteStep.new("flathub", "flathub", "https://flathub.org/repo/flathub.flatpakrepo", CHECKSUM)

    commands_for(step).first.argv.last(7).should eq(
      ["sudo", "flatpak", "remote-add", "--system", "--if-not-exists", "flathub", "<verified descriptor>"])
  end

  it "does not download the descriptor when flatpak is not installed" do
    step = Fluxion::FlatpakRemoteStep.new("flathub", "flathub", "https://flathub.invalid/x.flatpakrepo", CHECKSUM)

    execute(step, Fluxion::Executor::FakeShellRunner.new).as(Fluxion::StepResult::Failure)
      .error_message.should contain("flatpak is not on PATH")
  end
end

describe Fluxion::Executor::FlatpakProbe do
  it "asks only the installation the step names" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
    probe = Fluxion::Executor::FlatpakProbe.new

    probe.probe(item_of(apps(Fluxion::FlatpakScope::User, "org.gimp.GIMP")), runner)
    probe.probe(item_of(apps(Fluxion::FlatpakScope::System, "org.gimp.GIMP")), runner)

    runner.argv.should eq([
      ["flatpak", "list", "--user", "--columns=application,arch,branch"],
      ["flatpak", "list", "--system", "--columns=application,arch,branch"],
    ])
  end

  it "does not take an application installed for the user as installed system-wide" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
      .on("list --user", 0, "org.gimp.GIMP\tx86_64\tstable\n")
      .on("list --system", 0, "")
    probe = Fluxion::Executor::FlatpakProbe.new

    probe.probe(item_of(apps(Fluxion::FlatpakScope::User, "org.gimp.GIMP")), runner)
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    probe.probe(item_of(apps(Fluxion::FlatpakScope::System, "org.gimp.GIMP")), runner)
      .should be_a(Fluxion::InstallationStatus::NotInstalled)
  end

  # The runner turns the tab between columns into a space; both must read.
  it "matches a reference that pins a branch against the branch column" do
    listing = "org.freedesktop.Platform x86_64 23.08\norg.freedesktop.Platform\tx86_64\t24.08\n"
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak").on("flatpak list", 0, listing)
    probe = Fluxion::Executor::FlatpakProbe.new

    {"org.freedesktop.Platform//24.08"               => true,
     "org.freedesktop.Platform/x86_64/23.08"         => true,
     "runtime/org.freedesktop.Platform/x86_64/24.08" => true,
     "org.freedesktop.Platform"                      => true,
     "org.freedesktop.Platform//25.08"               => false,
     "org.freedesktop.Platform/aarch64/24.08"        => false,
     "org.freedesktop.Platform.Locale"               => false,
    }.each do |reference, installed|
      status = probe.probe(item_of(apps(Fluxion::FlatpakScope::System, reference)), runner)
      status.installed?.should eq(installed), "#{reference} should be #{installed ? "installed" : "missing"}"
    end
  end

  it "reports Unknown when flatpak is not installed or cannot answer" do
    probe = Fluxion::Executor::FlatpakProbe.new
    item = item_of(apps(Fluxion::FlatpakScope::User, "org.gimp.GIMP"))

    probe.probe(item, Fluxion::Executor::FakeShellRunner.new)
      .should be_a(Fluxion::InstallationStatus::Unknown)
    probe.probe(item, Fluxion::Executor::FakeShellRunner.new.available("flatpak").on("flatpak list", 1))
      .should be_a(Fluxion::InstallationStatus::Unknown)
  end
end

describe Fluxion::Executor::FlatpakRemoteProbe do
  it "looks for the remote in the step's installation only" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
      .on("remotes --user", 0, "flathub\n")
      .on("remotes --system", 0, "fedora\n")
    probe = Fluxion::Executor::FlatpakRemoteProbe.new
    user = Fluxion::FlatpakRemoteStep.new("flathub", "flathub", "https://example.test/f.flatpakrepo", CHECKSUM,
      scope: Fluxion::FlatpakScope::User)
    system = Fluxion::FlatpakRemoteStep.new("flathub", "flathub", "https://example.test/f.flatpakrepo", CHECKSUM)

    probe.probe(item_of(user), runner).should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    probe.probe(item_of(system), runner).should be_a(Fluxion::InstallationStatus::NotInstalled)
    runner.argv.last.should eq(["flatpak", "remotes", "--system", "--columns=name"])
  end
end
