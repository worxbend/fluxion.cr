require "../spec_helper"

# What an AUR step asks of the machine: the helper's argv, the time a build
# gets, and — for `aur-helper` — which of the three ways to a helper is taken.
# e2e/scenarios/aur-* run the same paths against the real paru, yay, makepkg
# and pacman; these pin the decisions without a network.

private def erase(step : Fluxion::Step) : Fluxion::Step
  ([step] of Fluxion::Step).first
end

# The helper is built under the user's cache directory; a spec gets one of
# its own so nothing is written into the account running the suite.
private def with_private_cache(& : -> T) : T forall T
  directory = File.tempname("fluxion-cache")
  previous = ENV["XDG_CACHE_HOME"]?
  ENV["XDG_CACHE_HOME"] = directory
  begin
    yield
  ensure
    previous ? (ENV["XDG_CACHE_HOME"] = previous) : ENV.delete("XDG_CACHE_HOME")
    FileUtils.rm_rf(directory)
  end
end

private def execute(raw : Fluxion::Step, runner : Fluxion::Executor::FakeShellRunner) : Fluxion::StepResult
  step = erase(raw)
  executor = Fluxion::Executor::ExecutorRegistry.default.for(step).not_nil!
  with_private_cache { executor.execute(step, executor.items(step).first, runner) { } }
end

private def install_command(step : Fluxion::PackagesStep) : Fluxion::Executor::Command
  executor = Fluxion::Executor::PackagesExecutor.new
  erased = erase(step)
  executor.commands(erased, executor.items(erased).first).first
end

# Stands in for git and makepkg: a clone leaves a PKGBUILD and a .SRCINFO
# behind, and a build leaves a package (and its debug twin) in PKGDEST.
private class AurBuildRunner < Fluxion::Executor::FakeShellRunner
  property srcinfo = "pkgbase = paru-bin\n\tdepends = git\n\tdepends = libalpm.so>=15\n"

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    result = super(command, &sink)
    argv = command.argv

    if argv[0, 2] == ["git", "clone"] && result.success?
      Dir.mkdir_p(argv.last)
      File.write(File.join(argv.last, "PKGBUILD"), "pkgname=paru-bin\n")
      File.write(File.join(argv.last, ".SRCINFO"), srcinfo)
    elsif argv.first == "makepkg" && result.success?
      destination = command.env["PKGDEST"]
      File.write(File.join(destination, "paru-bin-2.2.1-1-x86_64.pkg.tar.zst"), "")
      File.write(File.join(destination, "paru-bin-debug-2.2.1-1-x86_64.pkg.tar.zst"), "")
      # What `BUILDENV=(... sign)` in makepkg.conf leaves beside the package.
      File.write(File.join(destination, "paru-bin-2.2.1-1-x86_64.pkg.tar.zst.sig"), "")
    end
    result
  end

  def joined : Array(String)
    argv.map(&.join(' '))
  end
end

describe "aur-packages" do
  it "gives a build two hours, where an apt package gets ten minutes" do
    aur = Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Paru, ["some-git"])
    repo = Fluxion::PackagesStep.new("repo", Fluxion::PackageManager::Apt, ["git"])

    install_command(aur).timeout.should eq(2.hours)
    install_command(repo).timeout.should eq(10.minutes)
  end

  it "gives a batch one package's time per member, declared or not" do
    usual = Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Paru, ["a", "b", "c"])
    declared = Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Paru, ["a", "b", "c"], timeout: 30.minutes)

    usual.batch_timeout(3).should eq(6.hours)
    declared.batch_timeout(3).should eq(90.minutes)
  end

  it "uses the timeout the profile gives" do
    step = Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Yay, ["chromium-git"], timeout: 6.hours)
    install_command(step).timeout.should eq(6.hours)
  end

  it "gives a batch each member's time" do
    step = erase(Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Paru, ["a", "b", "c"], timeout: 1.hour))
    executor = Fluxion::Executor::PackagesExecutor.new

    executor.batch_command(step, executor.items(step)).not_nil!.timeout.should eq(3.hours)
  end

  it "says how to get the helper when it is not installed, and runs nothing" do
    step = Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Paru, ["yay-bin"])
    runner = Fluxion::Executor::FakeShellRunner.new

    result = execute(step, runner).as(Fluxion::StepResult::Failure)

    result.exit_code.should eq(127)
    result.error_message.should contain("paru is not on PATH")
    result.error_message.should contain("kind aur-helper")
    runner.argv.should be_empty
  end

  it "installs when the helper is there" do
    step = Fluxion::PackagesStep.new("aur", Fluxion::PackageManager::Paru, ["yay-bin"])
    runner = Fluxion::Executor::FakeShellRunner.new.available("paru")

    execute(step, runner).should be_a(Fluxion::StepResult::Success)
    runner.ran?("paru -S --needed --noconfirm").should be_true
  end
end

describe Fluxion::Executor::AurHelperExecutor do
  it "does nothing when the helper is already on PATH" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("paru")

    execute(Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Paru), runner)
      .should be_a(Fluxion::StepResult::Success)
    runner.argv.should be_empty
  end

  it "installs it with pacman when a repository carries it" do
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -Si yay", 0)

    execute(Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Yay), runner)
      .should be_a(Fluxion::StepResult::Success)
    runner.argv.should eq([
      ["pacman", "-Si", "yay"],
      ["sudo", "pacman", "-S", "--needed", "--noconfirm", "yay"],
    ])
  end

  # `aur-helper` is often the first step of a profile, on a machine whose
  # databases are days old: `pacman -Si paru` still answers from them, and
  # the mirror no longer has the file they name.
  it "answers stale databases the way a package step does" do
    runner = Fluxion::Executor::FakeShellRunner.new
      .on("pacman -Si yay", 0)
      .on("pacman -S --needed", 1, "error: failed retrieving file 'yay-12.5.0-1-x86_64.pkg.tar.zst' from mirror\n")

    execute(Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Yay), runner)
      .should be_a(Fluxion::StepResult::Success)
    runner.argv.last.should eq(["sudo", "pacman", "-Syu", "--noconfirm", "--needed", "yay"])
  end

  it "installs nothing with pacman while a failed system upgrade stands" do
    upgrades = Fluxion::Executor::PacmanUpgrades.new
    runner = Fluxion::Executor::FakeShellRunner.new
      .on("pacman -Si yay", 0)
      .on("pacman -Qu", 0, "glibc 2.40-1 -> 2.41-1\n")
    upgrades.failed(runner)
    step = erase(Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Yay))
    executor = Fluxion::Executor::AurHelperExecutor.new(upgrades)

    result = executor.execute(step, executor.items(step).first, runner) { }.should be_a(Fluxion::StepResult::Failure)

    result.error_message.should contain("not installing against databases newer than the system")
    runner.ran?("pacman -S ").should be_false
  end

  it "builds the -bin package from the AUR when no repository does" do
    runner = AurBuildRunner.new
    runner.on("pacman -Si paru", 1)
    runner.on("pacman -T", 127, "libalpm.so>=15\n")

    execute(Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Paru), runner)
      .should be_a(Fluxion::StepResult::Success)

    joined = runner.joined
    joined[1].should eq("sudo pacman -S --needed --noconfirm base-devel git")
    joined[2].should match(%r{\Agit clone --quiet https://aur\.archlinux\.org/paru-bin\.git /.+/paru-bin\z})
    # Only what pacman called unsatisfied, and as a dependency.
    joined[3].should eq("pacman -T git libalpm.so>=15")
    joined[4].should eq("sudo pacman -S --needed --noconfirm --asdeps libalpm.so>=15")
    joined[5].should eq("makepkg --noconfirm")
    joined[6].should match(%r{\Asudo pacman -U --needed --noconfirm /\S+/paru-bin-2\.2\.1-1-x86_64\.pkg\.tar\.zst\z})
    joined.size.should eq(7)
  end

  it "never lets makepkg escalate or install by itself" do
    runner = AurBuildRunner.new
    runner.on("pacman -Si paru", 1)
    execute(Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Paru), runner)

    makepkg = runner.commands.find!(&.argv.first.==("makepkg"))
    makepkg.argv.should eq(["makepkg", "--noconfirm"])
    makepkg.working_dir.not_nil!.should end_with("/paru-bin")
    # Under the cache directory, not the tmpfs /tmp.
    makepkg.working_dir.not_nil!.should contain("/fluxion/aur-helper/build")
    runner.argv.none? { |argv| argv.first == "sudo" && argv.includes?("makepkg") }.should be_true
  end

  it "checks out the pinned commit before building" do
    commit = "0123456789abcdef0123456789abcdef01234567"
    runner = AurBuildRunner.new
    runner.on("pacman -Si paru", 1)
    step = Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Paru, "paru", commit)

    execute(step, runner).should be_a(Fluxion::StepResult::Success)

    joined = runner.joined
    clone = joined.index!(&.starts_with?("git clone --quiet https://aur.archlinux.org/paru.git"))
    joined[clone + 1].should match(/\Agit -C \S+ checkout --quiet --detach #{commit}\z/)
  end

  it "stops at the stage that failed and reports what it said" do
    runner = AurBuildRunner.new
    runner.on("pacman -Si paru", 1)
    runner.on("makepkg", Fluxion::ProcessResult.new(4, "==> ERROR: A failure occurred in package()."))

    result = execute(Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Paru), runner)
      .as(Fluxion::StepResult::Failure)

    result.exit_code.should eq(4)
    result.error_message.should contain("makepkg --noconfirm exited 4")
    result.error_message.should contain("A failure occurred in package()")
    runner.ran?("pacman -U").should be_false
  end

  it "says so when the AUR has no such package" do
    runner = Fluxion::Executor::FakeShellRunner.new.on("pacman -Si paru", 1)
    step = Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Paru, "no-such-helper")

    execute(step, runner).as(Fluxion::StepResult::Failure)
      .error_message.should contain("holds no PKGBUILD")
  end
end

describe Fluxion::Executor::SrcInfo do
  it "reads run, build and check dependencies, for this architecture only" do
    text = <<-SRCINFO
      pkgbase = paru
      \tpkgdesc = Feature packed AUR helper
      \tmakedepends = cargo
      \tcheckdepends = git
      \tdepends = libalpm.so>=15
      \tdepends = git
      \tdepends_#{Fluxion::Executor::SrcInfo::ARCHITECTURE} = only-here
      \tdepends_riscv64 = never
      \toptdepends = bat: colored pkgbuild printing

      pkgname = paru
      SRCINFO

    Fluxion::Executor::SrcInfo.dependencies(text)
      .should eq(["cargo", "git", "libalpm.so>=15", "only-here"])
  end
end

describe Fluxion::Executor::AurHelperProbe do
  it "answers by whether the command exists" do
    probe = Fluxion::Executor::AurHelperProbe.new
    item = Fluxion::StepItem.new("helper", "paru", Fluxion::ItemType::AurHelper)

    probe.probe(item, Fluxion::Executor::FakeShellRunner.new.available("paru"))
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    probe.probe(item, Fluxion::Executor::FakeShellRunner.new)
      .should be_a(Fluxion::InstallationStatus::NotInstalled)
  end

  it "is the probe the registry picks for the kind" do
    step = Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Yay)
    item = Fluxion::StepItem.new("helper", "yay", step.item_type, step: step)

    Fluxion::Executor::ProbeRegistry.default.probe(item, Fluxion::Executor::FakeShellRunner.new.available("yay"))
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
  end
end
