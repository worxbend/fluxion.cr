require "../spec_helper"

private def removal(manager : Fluxion::PackageManager, packages : Array(String),
                    scope : Fluxion::FlatpakScope = Fluxion::FlatpakScope::System) : Fluxion::PackageRemovalStep
  Fluxion::PackageRemovalStep.new("debloat", manager, packages, scope: scope)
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

  it "removes a repository-qualified name by the name the local database has" do
    removal(Fluxion::PackageManager::Pacman, %w[extra/tree]).removal_argv("extra/tree")
      .should eq(%w[sudo pacman -Rns --noconfirm tree])
  end

  # Unscoped and unprivileged, the uninstall went to polkit for a system
  # application — "Unable to connect to system bus" anywhere without an agent —
  # and could not choose at all when the application was in both installations.
  it "uninstalls a flatpak from the installation it names, the system one through sudo" do
    removal(Fluxion::PackageManager::Flatpak, %w[org.example.App]).removal_argv("org.example.App")
      .should eq(%w[sudo flatpak uninstall --system --noninteractive -y org.example.App])
    removal(Fluxion::PackageManager::Flatpak, %w[org.example.App], Fluxion::FlatpakScope::User)
      .removal_argv("org.example.App")
      .should eq(%w[flatpak uninstall --user --noninteractive -y org.example.App])
  end

  it "fingerprints a user-scope removal apart from a system one" do
    removal(Fluxion::PackageManager::Flatpak, %w[org.example.App]).items.map(&.fingerprint_tag).should eq(%w[absent])
    removal(Fluxion::PackageManager::Flatpak, %w[org.example.App], Fluxion::FlatpakScope::User)
      .items.map(&.fingerprint_tag).should eq(%w[absent-user])
  end
end

describe Fluxion::Executor::PackageRemovalProbe do
  probe = Fluxion::Executor::PackageRemovalProbe.new

  it "is satisfied when pacman does not know the package" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Qq tree", 1)

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree"), runner)
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
  end

  # The status is what a converging apply prints as the skip reason.
  it "words a satisfied removal as absent, not as installed" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Qq tree", 1)

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree"), runner)
      .to_s.should eq("already absent")
  end

  it "has work to do while the package is installed" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Qq tree", 0, "tree\n")

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree"), runner)
      .should be_a(Fluxion::InstallationStatus::NotInstalled)
  end

  it "does not claim absence it could not establish" do
    # Exit 127 from the query is not "not installed", and reading it as
    # satisfied would report a removal that never happened.
    broken = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Qq tree", 127)
    missing = Fluxion::Executor::FakeShellRunner.new

    item = item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree")
    probe.probe(item, broken).should be_a(Fluxion::InstallationStatus::Unknown)
    probe.probe(item, missing).should be_a(Fluxion::InstallationStatus::Unknown)
  end

  # `pacman -Q pulseaudio` answers "pipewire-pulse 1.4" on a machine where
  # that package provides the name, and `pacman -R pulseaudio` then says
  # "target not found" — on every apply, for a state that already holds.
  it "is satisfied when only another package provides the name" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman")
      .on("pacman -Qq pulseaudio", 0, "pipewire-pulse\n")
      .on("pacman -Qgq pulseaudio", Fluxion::ProcessResult.new(1, "error: group 'pulseaudio' was not found"))

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[pulseaudio]), "pulseaudio"), runner)
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
  end

  it "has work to do while any member of a group is installed" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman")
      .on("pacman -Qq xorg-apps", Fluxion::ProcessResult.new(1, "error: package 'xorg-apps' was not found"))
      .on("pacman -Qgq xorg-apps", 0, "xorg-xrandr\n")

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[xorg-apps]), "xorg-apps"), runner)
      .should be_a(Fluxion::InstallationStatus::NotInstalled)
  end

  it "asks the local database for a repository-qualified name without the repository" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Qq tree", 0, "tree\n")

    probe.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[extra/tree]), "extra/tree"), runner)
      .should be_a(Fluxion::InstallationStatus::NotInstalled)
  end

  it "reads the flatpak listing of the installation the step names" do
    step = removal(Fluxion::PackageManager::Flatpak, %w[org.example.App org.example.Gone], Fluxion::FlatpakScope::User)
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
      .on("flatpak list --user", 0, "org.example.App\norg.freedesktop.Platform\n")

    probe.probe(item_of(step, "org.example.App"), runner).should be_a(Fluxion::InstallationStatus::NotInstalled)
    probe.probe(item_of(step, "org.example.Gone"), runner).should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    runner.ran?("flatpak list --user --columns").should be_true
  end

  it "is the probe the registry picks for a removal, and only for one" do
    registry = Fluxion::Executor::ProbeRegistry.default
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Qq tree", 1)

    registry.probe(item_of(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree"), runner)
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    package = Fluxion::StepItem.new("tools", "tree", Fluxion::ItemType::Package, package_manager: Fluxion::PackageManager::Pacman)
    runner.on("pacman -Q tree", 1)
    registry.probe(package, runner).should be_a(Fluxion::InstallationStatus::NotInstalled)
  end
end

describe Fluxion::Executor::PackageRemovalExecutor do
  it "removes a package that is installed" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Qq tree", 0, "tree\n")

    run(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree", runner).should be_a(Fluxion::StepResult::Success)
    runner.ran?("sudo pacman -Rns --noconfirm tree").should be_true
  end

  it "runs nothing for a package that is already absent" do
    # pacman exits 1 with "target not found", which would fail the second
    # apply of a profile whose first apply did exactly what it asked.
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman").on("pacman -Qq tree", 1)

    result = run(removal(Fluxion::PackageManager::Pacman, %w[tree]), "tree", runner)

    result.should be_a(Fluxion::StepResult::Skipped)
    result.as(Fluxion::StepResult::Skipped).reason.should eq("already absent")
    runner.ran?("pacman -Rns").should be_false
  end

  it "fails the item when pacman refuses, as it does for a package others depend on" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("pacman")
      .on("pacman -Qq glibc", 0, "glibc\n")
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
    result.step("apps-gone").as(Fluxion::PackageRemovalStep).scope.should eq(Fluxion::FlatpakScope::System)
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

  it "sees through a repository prefix" do
    messages = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS, distribution: "arch"), ProfileHelpers.arch_host).error_messages
      - name: tools
        kind: pacman-packages
        spec:
          packages: [extra/tree]
      - name: debloat
        kind: pacman-packages
        spec:
          state: absent
          packages: [tree]
      STEPS

    messages.join.should contain("step 'debloat' removes tree, which step 'tools' installs")
  end

  it "keeps the two Flatpak installations apart" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS, distribution: "arch"), ProfileHelpers.arch_host)
      - name: for-everyone
        kind: flatpak-packages
        spec:
          apps: [org.example.App]
      - name: not-mine
        kind: flatpak-packages
        spec:
          state: absent
          scope: user
          apps: [org.example.App]
      STEPS

    result.errors.should be_empty
    result.step("not-mine").as(Fluxion::PackageRemovalStep).scope.should eq(Fluxion::FlatpakScope::User)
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
