require "../spec_helper"

private APT_LOCKED = "E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 80066 (apt-get)\n" \
                     "E: Unable to acquire the dpkg frontend lock (/var/lib/dpkg/lock-frontend), is another process using it?\n"

# Answers a matching command as locked for its first `times` runs, then
# hands it to the usual fake answers.
private class LockedRunner < Fluxion::Executor::FakeShellRunner
  def initialize(@matching : String, @times : Int32, @message : String = APT_LOCKED, @exit_code : Int32 = 100)
    super()
  end

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    result = super(command, &sink)
    return result unless command.argv.join(' ').includes?(@matching) && @times > 0

    @times -= 1
    Fluxion::ProcessResult.new(@exit_code, @message)
  end
end

private PACMAN_LOCKED = "error: failed to init transaction (unable to lock database)\n" \
                        "error: could not lock database: File exists\n" \
                        "  if you're sure a package manager is not already\n" \
                        "  running, you can remove /var/lib/pacman/db.lck\n"

private def waiting(inner : Fluxion::Executor::ShellRunner,
                    cancellation : Fluxion::CancellationSignal = Fluxion::CancellationSignal.new,
                    budget : Time::Span = Fluxion::Executor::LockWaitingRunner::BUDGET,
                    stale_lock : Bool = false)
  pauses = [] of Time::Span
  runner = Fluxion::Executor::LockWaitingRunner.new(inner, cancellation, budget,
    ->(span : Time::Span) { pauses << span; nil }, -> { stale_lock })
  {runner, pauses}
end

private def pacman_install(*packages : String) : Fluxion::Executor::Command
  Fluxion::Executor::Command.new(Fluxion::PackageManager::Pacman.install_argv(packages.to_a))
end

# A scratch lock file and a scratch /proc holding one process per name.
private def with_lock_host(processes : Array(String), lock : Bool = true, & : String, String ->) : Nil
  directory = File.tempname("fluxion-lock-spec")
  proc = File.join(directory, "proc")
  processes.each_with_index do |name, index|
    Dir.mkdir_p(File.join(proc, (100 + index).to_s))
    File.write(File.join(proc, (100 + index).to_s, "comm"), name + "\n")
  end
  Dir.mkdir_p(File.join(proc, "self"))
  path = File.join(directory, "db.lck")
  File.write(path, "") if lock
  begin
    yield path, proc
  ensure
    FileUtils.rm_rf(directory) rescue nil
  end
end

private def install(*packages : String) : Fluxion::Executor::Command
  Fluxion::Executor::Command.new(["sudo", "apt-get", "install", "-y"] + packages.to_a)
end

describe Fluxion::Executor::LockWaitingRunner do
  it "runs a command again once another process lets go of the lock" do
    inner = LockedRunner.new("install -y virt-manager", 2)
    runner, pauses = waiting(inner)
    lines = [] of String

    result = runner.run(install("virt-manager")) { |line| lines << line }

    result.success?.should be_true
    inner.argv.size.should eq(3)
    pauses.should eq([5.seconds, 10.seconds])
    lines.count(&.includes?("apt-get is locked by another process")).should eq(2)
  end

  it "grows the pause up to its cap" do
    inner = LockedRunner.new("apt-get", 6)
    runner, pauses = waiting(inner)
    runner.run(install("vde2")).success?.should be_true

    pauses.should eq([5, 10, 20, 30, 30, 30].map(&.seconds))
  end

  it "gives up with the lock error once the budget is spent" do
    inner = LockedRunner.new("apt-get", 100)
    runner, pauses = waiting(inner, budget: 20.seconds)
    lines = [] of String

    result = runner.run(install("vde2")) { |line| lines << line }

    result.exit_code.should eq(100)
    result.stdout.should contain("Could not get lock")
    pauses.sum(Time::Span.zero).should eq(20.seconds)
    lines.last.should contain("giving up after waiting 20s")
  end

  it "does not wait again for later commands while the same lock is still held" do
    # A batch that gave up falls back to one process per package; each of
    # those would otherwise wait the whole budget again.
    inner = LockedRunner.new("apt-get", 100)
    runner, pauses = waiting(inner, budget: 20.seconds)
    runner.run(install("git", "curl"))
    waited = pauses.size

    runner.run(install("git")).exit_code.should eq(100)
    pauses.size.should eq(waited)
  end

  it "has the whole budget again for the next contention once the lock was released" do
    inner = LockedRunner.new("apt-get", 1)
    runner, _ = waiting(inner, budget: 5.seconds)
    runner.run(install("git")).success?.should be_true
    runner.waited.should eq(Time::Span.zero)
  end

  it "stops waiting when the user cancels" do
    cancellation = Fluxion::CancellationSignal.new
    inner = LockedRunner.new("apt-get", 100)
    runner = Fluxion::Executor::LockWaitingRunner.new(inner, cancellation, pause: ->(_span : Time::Span) { cancellation.cancel; nil })

    runner.run(install("git")).exit_code.should eq(100)
    inner.argv.size.should eq(1)
  end

  it "does not retry a failure that is not the lock" do
    inner = Fluxion::Executor::FakeShellRunner.new.on("apt-get", 100, "E: Unable to locate package nosuch\n")
    runner, pauses = waiting(inner)

    runner.run(install("nosuch")).exit_code.should eq(100)
    inner.argv.size.should eq(1)
    pauses.should be_empty
  end

  it "does not retry a profile's own shell command, which may not be safe to run twice" do
    inner = LockedRunner.new("bash", 1)
    runner, pauses = waiting(inner)

    runner.run(Fluxion::Executor::Command.new(["sudo", "/bin/bash", "-lc", "apt install ./x.deb"]))
      .exit_code.should eq(100)
    pauses.should be_empty
  end

  it "knows the lock messages of the other managers" do
    inner = LockedRunner.new("zypper", 1, "System management is locked by the application with pid 812 (zypper).", 7)
    runner, pauses = waiting(inner)

    runner.run(Fluxion::Executor::Command.new(["sudo", "zypper", "--non-interactive", "install", "git"]))
      .success?.should be_true
    pauses.size.should eq(1)
  end

  it "makes a package manager speak the language its lock message is matched in" do
    # Under a German or Ukrainian locale pacman translates "unable to lock
    # database", the wait never started, and a lock held for seconds failed
    # every package.
    inner = Fluxion::Executor::FakeShellRunner.new
    runner, _ = waiting(inner)

    runner.run(pacman_install("git"))
    runner.run(Fluxion::Executor::Command.new(["sudo", "apt-get", "update"], env: {"DEBIAN_FRONTEND" => "noninteractive"}))

    inner.commands[0].env.should eq({"LC_ALL" => "C"})
    inner.commands[1].env.should eq({"DEBIAN_FRONTEND" => "noninteractive", "LC_ALL" => "C"})
  end

  # paru runs makepkg, and so every build: English messages, but not an
  # ASCII character set for a build that reads UTF-8 files.
  it "keeps UTF-8 for an AUR helper, which also runs the builds" do
    inner = Fluxion::Executor::FakeShellRunner.new
    runner, _ = waiting(inner)

    runner.run(Fluxion::Executor::Command.new(["paru", "-S", "--needed", "some-aur-package"]))
    runner.run(Fluxion::Executor::Command.new(["yay", "-S", "--needed", "some-aur-package"]))

    inner.commands.map(&.env).should eq([{"LC_ALL" => "C.UTF-8", "LANGUAGE" => "C"}] * 2)
  end

  it "leaves the locale of a profile's own command alone" do
    inner = Fluxion::Executor::FakeShellRunner.new
    runner, _ = waiting(inner)

    runner.run(Fluxion::Executor::Command.new(["/bin/bash", "-lc", "pacman -Qi git"]))

    inner.commands.first.env.should be_empty
  end

  it "waits for pacman's lock while another package manager holds it" do
    inner = LockedRunner.new("pacman", 2, PACMAN_LOCKED, 1)
    runner, pauses = waiting(inner)

    runner.run(pacman_install("git")).success?.should be_true
    pauses.should eq([5.seconds, 10.seconds])
  end

  it "does not wait for a pacman lock nobody holds, and says how to clear it" do
    # The file is all there is to pacman's lock, and a killed pacman leaves
    # it. Waiting the budget out — fifteen minutes — released nothing.
    inner = LockedRunner.new("pacman", 100, PACMAN_LOCKED, 1)
    runner, pauses = waiting(inner, stale_lock: true)
    lines = [] of String

    result = runner.run(pacman_install("git")) { |line| lines << line }

    result.exit_code.should eq(1)
    pauses.should be_empty
    inner.argv.size.should eq(1)
    result.detail.should contain("/var/lib/pacman/db.lck is a stale lock")
    result.detail.should contain("sudo rm /var/lib/pacman/db.lck")
    lines.last.should contain("stale lock")
  end

  it "does not ask about a stale pacman lock on behalf of another manager" do
    inner = LockedRunner.new("apt-get", 1)
    runner, pauses = waiting(inner, stale_lock: true)

    runner.run(install("git")).success?.should be_true
    pauses.size.should eq(1)
  end

  it "looks past a normalised sudo marker" do
    Fluxion::Executor::LockWaitingRunner.target(["/usr/bin/sudo", "-n", "--", "/usr/bin/apt-get", "update"])
      .should eq("apt-get")
  end
end

describe Fluxion::Executor::Orchestrator do
  it "waits out a held package lock instead of failing every package" do
    inner = LockedRunner.new("install -y git curl", 2)
    orchestrator = Fluxion::Executor::Orchestrator.new(inner, lock_pause: ->(_span : Time::Span) { nil })
    step = Fluxion::PackagesStep.new("tools", Fluxion::PackageManager::Apt, %w[git curl])
    profile = Fluxion::Profile.new("test", Fluxion::TargetOs.new(Fluxion::Distribution::Ubuntu),
      [Fluxion::Phase.new("base", [step] of Fluxion::Step, [] of String, Fluxion::RestartPolicy::None.new, true)])

    summary = orchestrator.run(profile, Fluxion::Executor::RunOptions.new, Fluxion::RecordingExecutionListener.new)

    summary.succeeded.should eq(2)
    summary.failed.should eq(0)
    inner.argv.size.should eq(3)
  end
end

describe Fluxion::Executor::PacmanLock do
  it "calls a lock file with no package manager running stale" do
    with_lock_host(%w[bash systemd fluxion]) do |lock, proc|
      Fluxion::Executor::PacmanLock.stale?(lock, proc).should be_true
    end
  end

  it "does not call a lock stale while pacman or a front end to it is running" do
    %w[pacman pamac-daemon packagekitd paru yay makepkg].each do |owner|
      with_lock_host(["bash", owner]) do |lock, proc|
        Fluxion::Executor::PacmanLock.stale?(lock, proc).should be_false
      end
    end
  end

  it "has nothing to call stale when there is no lock file" do
    with_lock_host(%w[bash], lock: false) do |lock, proc|
      Fluxion::Executor::PacmanLock.stale?(lock, proc).should be_false
    end
  end

  it "assumes somebody holds the lock when it cannot look" do
    with_lock_host(%w[bash]) do |lock, proc|
      Fluxion::Executor::PacmanLock.stale?(lock, File.join(proc, "missing")).should be_false
    end
  end
end
