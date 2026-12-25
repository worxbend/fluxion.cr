require "../spec_helper"

# `spec.sources` entries run just before the first step that installs with
# their package manager — not before every phase, which was too early for a
# manager the profile itself installs. e2e/scenarios/flatpak-sources-lazy is
# the same thing on a machine that really has no flatpak.

private CHECKSUM = Fluxion::Checksum.new(Fluxion::ChecksumAlgorithm::Sha256, "a" * 64)

private def pacman(name : String, *packages : String) : Fluxion::Step
  Fluxion::PackagesStep.new(name, Fluxion::PackageManager::Pacman, packages.to_a).as(Fluxion::Step)
end

private def flatpaks(name : String, *ids : String) : Fluxion::Step
  Fluxion::FlatpakStep.new(name, ids.to_a, scope: Fluxion::FlatpakScope::User).as(Fluxion::Step)
end

# Stands in for a repository: one command, so its place in the run can be read
# from the runner.
private def source(name : String, manager : Fluxion::PackageManager) : Fluxion::SourceSetup
  step = Fluxion::ShellCommandStep.new(name, [Fluxion::ShellCommandItem.new(name, argv: ["setup-source", name])])
  Fluxion::SourceSetup.new(step, manager)
end

private def profile(phases : Array(Fluxion::Phase), sources : Array(Fluxion::SourceSetup)) : Fluxion::Profile
  Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Arch), phases, source_setups: sources)
end

# Forced, so the runner sees only the commands that do the work: these
# examples are about the order of those, and a converging run would put each
# item's probe in between.
private def run(subject : Fluxion::Profile, runner : Fluxion::Executor::FakeShellRunner,
                options : Fluxion::Executor::RunOptions = Fluxion::Executor::RunOptions.new(
                  mode: Fluxion::Executor::RunMode::Force))
  listener = Fluxion::RecordingExecutionListener.new
  summary = Fluxion::Executor::Orchestrator.new(runner).run(subject, options, listener, Fluxion::CancellationSignal.new)
  {summary, listener}
end

private def order(runner : Fluxion::Executor::FakeShellRunner) : Array(String)
  runner.argv.map { |argv| argv.first == "setup-source" ? "source:#{argv.last}" : argv.last }
end

describe "source setups" do
  it "run just before the first step that uses their manager, after the steps before it" do
    subject = profile([
      Fluxion::Phase.new("packages", [pacman("base", "flatpak")]),
      Fluxion::Phase.new("desktop", [flatpaks("apps", "org.gimp.GIMP"), flatpaks("more", "org.kde.krita")], ["packages"]),
    ], [source("flathub", Fluxion::PackageManager::Flatpak)])
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")

    summary, _ = run(subject, runner)

    summary.ok?.should be_true
    # Once, and not again for the second flatpak step.
    order(runner).should eq(["flatpak", "source:flathub", "org.gimp.GIMP", "org.kde.krita"])
  end

  it "run in declaration order, each manager's when that manager is first used" do
    subject = profile([
      Fluxion::Phase.new("all", [flatpaks("apps", "org.gimp.GIMP"), pacman("base", "git")]),
    ], [
      source("chaotic", Fluxion::PackageManager::Pacman),
      source("flathub", Fluxion::PackageManager::Flatpak),
      source("flathub-beta", Fluxion::PackageManager::Flatpak),
    ])
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")

    run(subject, runner)

    order(runner).should eq(["source:flathub", "source:flathub-beta", "org.gimp.GIMP", "source:chaotic", "git"])
  end

  it "treat an AUR helper's step as a pacman one" do
    aur = Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Paru, ["yay-bin"]).as(Fluxion::Step)
    subject = profile([Fluxion::Phase.new("all", [aur])], [source("chaotic", Fluxion::PackageManager::Pacman)])
    runner = Fluxion::Executor::FakeShellRunner.new.available("paru")

    run(subject, runner)

    order(runner).should eq(["source:chaotic", "yay-bin"])
  end

  it "do not run when no step that ran uses the manager" do
    subject = profile([Fluxion::Phase.new("all", [pacman("base", "git")])],
      [source("flathub", Fluxion::PackageManager::Flatpak)])
    runner = Fluxion::Executor::FakeShellRunner.new

    run(subject, runner)

    order(runner).should eq(["git"])
  end

  it "fail every step that installs from them, and nothing else" do
    subject = profile([
      Fluxion::Phase.new("desktop", [flatpaks("apps", "org.gimp.GIMP"), flatpaks("more", "org.kde.krita")]),
      Fluxion::Phase.new("packages", [pacman("base", "git")]),
    ], [source("flathub", Fluxion::PackageManager::Flatpak)])
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak").on("setup-source flathub", 1)

    summary, listener = run(subject, runner)

    # Package steps tolerate a failed item, so the phase is not failed and
    # nothing is blocked; the run is still not ok.
    summary.ok?.should be_false
    summary.failed_phases.should be_empty
    order(runner).should eq(["source:flathub", "git"])
    blocked = listener.results.select(Fluxion::StepResult::Failure).map(&.error_message)
      .select(&.includes?("source setup 'flathub' failed"))
    blocked.size.should eq(2)
  end

  it "are described where they would run, in a preview, and block nothing there" do
    subject = profile([Fluxion::Phase.new("desktop", [flatpaks("apps", "org.gimp.GIMP")])],
      [source("flathub", Fluxion::PackageManager::Flatpak)])
    runner = Fluxion::Executor::FakeShellRunner.new
    options = Fluxion::Executor::RunOptions.new(dry_run: true)

    summary, listener = run(subject, runner, options)

    runner.argv.should be_empty
    previews = listener.results.select(Fluxion::StepResult::DryRun)
    previews.map(&.item).should eq(["flathub", "org.gimp.GIMP"])
    summary.ok?.should be_true
  end
end
