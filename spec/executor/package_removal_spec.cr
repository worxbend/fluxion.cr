require "../spec_helper"

private def removal(manager : Fluxion::PackageManager, packages : Array(String)) : Fluxion::PackageRemovalStep
  Fluxion::PackageRemovalStep.new("debloat", manager, packages)
end

private def item_of(step : Fluxion::PackageRemovalStep, key : String) : Fluxion::StepItem
  Fluxion::Executor::PackageRemovalExecutor.new.items(step).find! { |item| item.key == key }
end

private def run(step : Fluxion::PackageRemovalStep, key : String, runner : Fluxion::Executor::FakeShellRunner) : Fluxion::StepResult
  Fluxion::Executor::PackageRemovalExecutor.new.execute(step, item_of(step, key), runner) { }
end

describe Fluxion::PackageRemovalStep do
  it "labels each item as a removal, so a plan cannot be read as an installation" do
    step = removal(Fluxion::PackageManager::Pacman, %w[tree bc])

    step.items.map(&.label).should eq(["remove tree", "remove bc"])
    step.items.map(&.key).should eq(%w[tree bc])
    step.summary.should eq("remove 2 pacman packages")
    step.item_type.should eq(Fluxion::ItemType::PackageRemoval)
  end

  it "removes with pacman whichever helper installed the package" do
    # An AUR helper would escalate on its own and prompt; a built AUR package
    # is an ordinary pacman package.
    [Fluxion::PackageManager::Pacman, Fluxion::PackageManager::Paru, Fluxion::PackageManager::Yay].each do |manager|
      removal(manager, %w[tree]).removal_argv("tree").should eq(%w[sudo pacman -Rns --noconfirm tree])
    end
  end

  it "uninstalls a flatpak without asking" do
    removal(Fluxion::PackageManager::Flatpak, %w[org.example.App]).removal_argv("org.example.App")
      .should eq(%w[flatpak uninstall -y --noninteractive org.example.App])
  end
end

describe Fluxion::Executor::PackageRemovalProbe do
  probe = Fluxion::Executor::PackageRemovalProbe.new

  it "is satisfied when pacman does not know the package" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q tree", 1)

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree"), runner)
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
  end

  # The status is what a converging apply prints as the skip reason.
  it "words a satisfied removal as absent, not as installed" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q tree", 1)

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree"), runner)
      .to_s.should eq("already absent")
  end

  it "has work to do while the package is installed" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q tree", 0, "tree 2.2.1-1\n")

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree"), runner)
      .should be_a(Fluxion::InstallationStatus::NotInstalled)
  end

  it "does not claim absence it could not establish" do
    # Exit 127 from the query is not "not installed", and reading it as
    # satisfied would report a removal that never happened.
    broken = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q tree", 127)
    missing = Fluxion::Executor::FakeShellRunner.new

    item = item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree")
    probe.probe(item, broken).should be_a(Fluxion::InstallationStatus::Unknown)
    probe.probe(item, missing).should be_a(Fluxion::InstallationStatus::Unknown)
  end

  it "reads the flatpak listing for an app" do
    step = removal(Fluxion::PackageManager::Flatpak, %w[org.example.App org.example.Gone])
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
      .on("flatpak list", 0, "org.example.App\norg.freedesktop.Platform\n")

    probe.probe(item_of(step, "org.example.App"), runner).should be_a(Fluxion::InstallationStatus::NotInstalled)
    probe.probe(item_of(step, "org.example.Gone"), runner).should be_a(Fluxion::InstallationStatus::InstalledByProbe)
  end

  it "is the probe the registry picks for a removal, and only for one" do
    registry = Fluxion::Executor::ProbeRegistry.default
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q tree", 1)

    registry.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree"), runner)
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    package = Fluxion::StepItem.new("tools", "tree", Fluxion::ItemType::Package, package_manager: Fluxion::PackageManager::Pacman)
    registry.probe(package, runner).should be_a(Fluxion::InstallationStatus::NotInstalled)
  end
end

describe Fluxion::Executor::PackageRemovalExecutor do
  it "removes a package that is installed" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q tree", 0, "tree 2.2.1-1\n")

    run(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree", runner).should be_a(Fluxion::StepResult::Success)
    runner.ran?("sudo pacman -Rns --noconfirm tree").should be_true
  end

  it "runs nothing for a package that is already absent" do
    # pacman exits 1 with "target not found", which would fail the second
    # apply of a profile whose first apply did exactly what it asked.
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Q tree", 1)

    result = run(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree", runner)

    result.should be_a(Fluxion::StepResult::Skipped)
    result.as(Fluxion::StepResult::Skipped).reason.should eq("already absent")
    runner.ran?("pacman -Rns").should be_false
  end

  it "fails the item when pacman refuses, as it does for a package others depend on" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman")
      .on("pacman -Q glibc", 0, "glibc 2.40-1\n")
      .on("pacman -Rns", Fluxion::ProcessResult.new(1, "error: failed to prepare transaction (could not satisfy dependencies)"))

    result = run(removal(Fluxion::PackageManager::Pacman, %w[glibc]), "glibc", runner)

    result.should be_a(Fluxion::StepResult::Failure)
    result.as(Fluxion::StepResult::Failure).error_message.should contain("could not satisfy dependencies")
  end

  it "previews the removal command for a dry run" do
    step = removal(Fluxion::PackageManager::Pacman, %w[tree])
    preview = Fluxion::Executor::PackageRemovalExecutor.new.preview(step, item_of(step, "tree"))

    preview.would_execute.join(' ').should contain("pacman -Rns --noconfirm tree")
  end

  it "is the executor the registry picks" do
    Fluxion::Executor::ExecutorRegistry.default.for(removal(Fluxion::PackageManager::Pacman, %w[tree]))
      .should be_a(Fluxion::Executor::PackageRemovalExecutor)
  end
end

describe "state: absent in a profile" do
  it "turns a pacman, AUR or flatpak step into a removal" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS, distribution: "arch"), ProfileHelpers.arch_host)
      - name: debloat
        kind: pacman-packages
        spec:
          state: absent
          packages: [cachyos-hello]
      - name: aur-gone
        kind: aur-packages
        spec:
          state: absent
          packageManager: paru
          packages: [some-bin]
      - name: apps-gone
        kind: flatpak-packages
        spec:
          state: absent
          apps: [org.example.App]
      - name: kept
        kind: pacman-packages
        spec:
          state: present
          packages: [git]
      STEPS

    result.errors.should be_empty
    %w[debloat aur-gone apps-gone].each { |name| result.step(name).should be_a(Fluxion::PackageRemovalStep) }
    result.step("apps-gone").as(Fluxion::PackageRemovalStep).package_manager.should eq(Fluxion::PackageManager::Flatpak)
    result.step("kept").should be_a(Fluxion::PackagesStep)
  end

  it "rejects a state it does not know, actions on a removal, and the field on other managers" do
    messages = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS, distribution: "arch"), ProfileHelpers.arch_host).error_messages
      - name: typo
        kind: pacman-packages
        spec:
          state: abscent
          packages: [a]
      - name: acted
        kind: pacman-packages
        spec:
          state: absent
          actions: [{action: sync-upgrade}]
          packages: [b]
      - name: crates
        kind: cargo-packages
        spec:
          state: absent
          packages: [c]
      STEPS

    messages.should contain("error spec.phases[0].steps[0].spec.state: unsupported state 'abscent' (one of present, absent)")
    messages.should contain("error spec.phases[0].steps[1].spec.actions: cannot be combined with state: absent " \
                            "(actions run before an installation; put them in a step that installs)")
    messages.join('\n').should contain("spec.phases[0].steps[2].spec.state: unknown field 'state'")
  end

  it "refuses a package that one step installs and another removes" do
    messages = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS, distribution: "arch"), ProfileHelpers.arch_host).error_messages
      - name: tools
        kind: pacman-packages
        spec:
          packages: [tree, bc]
      - name: debloat
        kind: aur-packages
        spec:
          state: absent
          packageManager: yay
          packages: [tree]
      STEPS

    messages.should eq(["error spec.phases: step 'debloat' removes tree, which step 'tools' installs " \
                        "(a package is either present or absent; guard one of the steps with when)"])
  end

  it "allows it when a guard keeps the two apart on this host" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS, distribution: "arch"), ProfileHelpers.arch_host)
      - name: tools
        kind: pacman-packages
        when: {hostname: other-box}
        spec:
          packages: [tree]
      - name: debloat
        kind: pacman-packages
        spec:
          state: absent
          packages: [tree]
      STEPS

    result.errors.should be_empty
  end
end
