require "../spec_helper"

private def command(*argv : String, **options)
  Fluxion::Executor::Command.new(argv.to_a, **options)
end

describe Fluxion::Executor::SystemShellRunner do
  runner = Fluxion::Executor::SystemShellRunner.new

  it "runs a command and captures its output" do
    result = runner.run(command("/bin/echo", "hello"))
    result.success?.should be_true
    result.exit_code.should eq(0)
    result.stdout.should contain("hello")
  end

  it "reports a nonzero exit code" do
    result = runner.run(command("/bin/sh", "-c", "exit 3"))
    result.success?.should be_false
    result.exit_code.should eq(3)
  end

  it "merges stderr into the captured output" do
    # A failure message is worth more with its surrounding output in order, so
    # the two streams are interleaved rather than kept apart.
    result = runner.run(command("/bin/sh", "-c", "echo out; echo err >&2"))
    result.stdout.should contain("out")
    result.stdout.should contain("err")
  end

  it "streams output lines as they arrive" do
    lines = [] of String
    runner.run(command("/bin/sh", "-c", "echo one; echo two")) { |line| lines << line }
    lines.should eq(["one", "two"])
  end

  it "passes environment values through" do
    result = runner.run(command("/bin/sh", "-c", "echo $FLUXION_SPEC",
      env: {"FLUXION_SPEC" => "present"}))
    result.stdout.should contain("present")
  end

  it "runs in the requested working directory" do
    directory = File.tempname("fluxion-cwd")
    Dir.mkdir_p(directory)
    begin
      result = runner.run(command("/bin/sh", "-c", "pwd", working_dir: directory))
      result.stdout.should contain(File.basename(directory))
    ensure
      Dir.delete(directory)
    end
  end

  it "kills a command that outruns its timeout" do
    result = runner.run(command("/bin/sleep", "30", timeout: 200.milliseconds))
    result.success?.should be_false
    result.exit_code.should eq(Fluxion::Executor::SystemShellRunner::TIMEOUT_EXIT_CODE)
    result.stderr.should contain("timed out")
  end

  it "stops what a timed-out command started, not only the command" do
    marker = File.tempname("fluxion-runner-child")
    script = "/bin/sleep 71 & echo $! > #{marker}; /bin/sleep 72"

    result = runner.run(command("/bin/sh", "-c", script, timeout: 300.milliseconds))

    result.exit_code.should eq(Fluxion::Executor::SystemShellRunner::TIMEOUT_EXIT_CODE)
    result.stderr.should_not contain("could not be stopped")
    Process.exists?(File.read(marker).strip.to_i64).should be_false
  ensure
    File.delete?(marker) if marker
  end

  it "reports a command a signal killed as 128 plus the signal, the way a shell does" do
    result = runner.run(command("/bin/sh", "-c", "kill -TERM $$"))
    result.exit_code.should eq(128 + Signal::TERM.value)
  end

  it "stops the commands in flight when asked to, and lets their runs return" do
    done = Channel(Fluxion::ProcessResult).new
    spawn { done.send(runner.run(command("/bin/sleep", "73", timeout: 1.minute))) }
    until Fluxion::Executor::SystemShellRunner.running?
      sleep 10.milliseconds
    end

    Fluxion::Executor::SystemShellRunner.stop_running
    result = done.receive

    result.exit_code.should eq(128 + Signal::INT.value)
    Fluxion::Executor::SystemShellRunner.running?.should be_false
  end

  it "reports a missing executable rather than raising" do
    result = runner.run(command("/definitely/missing/fluxion-binary"))
    result.success?.should be_false
    result.stderr.should contain("Failed to start process")
  end

  it "redacts secrets out of streamed output" do
    secret = [Fluxion::ShellEnvironmentVariable.new("TOKEN", "hunter2seekrit", true)]
    lines = [] of String
    runner.run(command("/bin/echo", "value hunter2seekrit", sensitive: secret)) { |line| lines << line }
    lines.join.should contain("<redacted>")
    lines.join.should_not contain("hunter2seekrit")
  end

  it "strips escape sequences out of streamed output" do
    lines = [] of String
    # Through the shell rather than /bin/printf: on Alpine — which is what CI
    # runs — printf is a builtin and that path does not exist, so the spec
    # would pass by producing no output at all.
    runner.run(command("/bin/sh", "-c", "printf '\\033[31mred\\n'")) { |line| lines << line }
    lines.join.should eq("red")
  end

  it "does not deadlock on output larger than a pipe buffer" do
    result = runner.run(command("/bin/sh", "-c", "seq 1 20000", timeout: 30.seconds))
    result.success?.should be_true
    result.stdout.should contain("20000")
  end

  it "keeps output the process wrote before it exited even when the sink is slow" do
    # Output is read on a fiber of its own, and that fiber only makes progress
    # while the sink lets it. A sink that stalls on its first line parks the
    # reading fiber for long enough that the process finishes and its output is
    # left sitting in the pipe unread — the moment at which closing the pipe
    # would throw that output away instead of reporting it.
    lines = [] of String
    stalled = false

    result = runner.run(command("/bin/sh", "-c", "seq 1 5000", timeout: 30.seconds)) do |line|
      unless stalled
        stalled = true
        sleep 100.milliseconds
      end
      lines << line
    end

    result.success?.should be_true
    lines.size.should eq(5000)
    lines.last.should eq("5000")
    result.stdout.should contain("\n5000\n")
    result.stdout.should_not contain("drain budget ran out")
  end

  it "does not leak the pipe it read the output through" do
    # Not a regression test — the pipe was closed before the drain wait existed
    # too. It pins the new close placement: the drain returns without closing
    # when the stream ended on its own, so the unconditional close after it is
    # now the only one on that path, and counting the process's own descriptors
    # is the way to notice if it is ever dropped.
    pending! "no /proc on this host" unless Dir.exists?("/proc/self/fd")

    runner.run(command("/bin/echo", "warm-up"))
    before = Dir.children("/proc/self/fd").size
    20.times { runner.run(command("/bin/echo", "hi")) }

    Dir.children("/proc/self/fd").size.should be <= before + 2
  end
end

describe Fluxion::Executor::Command do
  it "masks secrets in its preview" do
    secret = [Fluxion::ShellEnvironmentVariable.new("TOKEN", "ghp_abcdef", true)]
    command = Fluxion::Executor::Command.new(["curl", "-H", "Authorization: Bearer ghp_abcdef"],
      sensitive: secret)
    command.preview.join(' ').should_not contain("ghp_abcdef")
  end

  it "treats only its configured codes as success" do
    command = Fluxion::Executor::Command.new(["dnf", "check-update"], success_codes: Set{0, 100})
    command.success?(100).should be_true
    command.success?(1).should be_false
  end
end

describe Fluxion::Executor::Sudo do
  it "recognises a privileged invocation" do
    Fluxion::Executor::Sudo.invocation?(["sudo", "dnf", "install"]).should be_true
    Fluxion::Executor::Sudo.invocation?(["/usr/bin/sudo", "dnf"]).should be_true
    Fluxion::Executor::Sudo.invocation?(["dnf", "install"]).should be_false
    Fluxion::Executor::Sudo.invocation?([] of String).should be_false
  end

  it "leaves an unprivileged command untouched" do
    argv = ["paru", "-S", "--noconfirm", "yay-bin"]
    Fluxion::Executor::Sudo.for_effect(argv).should eq(argv)
  end

  it "rewrites a privileged command to a non-interactive form with a resolved target" do
    # The toolchain image these specs run in has no sudo, a workstation does;
    # either way the answer is checked rather than skipped.
    unless Fluxion::Executor::Sudo.available?
      expect_raises(Fluxion::ExecutionError, /sudo is not available from a trusted root-owned system directory/) do
        Fluxion::Executor::Sudo.for_effect(["sudo", "env", "A=1"], root: false)
      end
      next
    end

    effect = Fluxion::Executor::Sudo.for_effect(["sudo", "env", "A=1"], root: false)
    # `-n` is what stops a privileged step from silently waiting for a password
    # on a terminal nobody is watching.
    effect.should eq([Fluxion::Executor::Sudo.resolve("sudo"), "-n", "--",
                      Fluxion::Executor::Sudo.resolve("env"), "A=1"])
  end

  it "drops sudo, and still resolves the target, when already root" do
    effect = Fluxion::Executor::Sudo.for_effect(["sudo", "env", "A=1"], root: true)

    effect.should eq([Fluxion::Executor::Sudo.resolve("env"), "A=1"])
  end

  it "refuses a privileged command with no target" do
    expect_raises(Fluxion::ExecutionError, /no executable target/) do
      Fluxion::Executor::Sudo.for_effect(["sudo", "-i"])
    end
  end

  it "refuses to resolve an executable outside the trusted system directories" do
    expect_raises(Fluxion::ExecutionError, /trusted root-owned system/) do
      Fluxion::Executor::Sudo.resolve("/tmp/definitely-not-trusted")
    end
  end

  it "refuses a name that is really a path" do
    expect_raises(Fluxion::ExecutionError, /trusted root-owned system directory/) do
      Fluxion::Executor::Sudo.resolve("../../tmp/evil")
    end
  end

  it "refuses a path that escapes a system directory lexically" do
    expect_raises(Fluxion::ExecutionError, /trusted root-owned system executable/) do
      Fluxion::Executor::Sudo.resolve("/usr/bin/../../tmp/evil")
    end
  end

  it "resolves a system executable to its real path" do
    # `env` rather than `sudo`: every host has it, so this never has to be
    # skipped for want of the thing being resolved.
    resolved = Fluxion::Executor::Sudo.resolve("env")
    resolved.should eq(File.realpath(resolved))
    File.info(resolved).owner_id.should eq("0")
  end

  it "trusts a root-owned system entry that links into another root-owned tree" do
    # Ubuntu 26.04 ships coreutils this way: `/usr/bin/install` is a symlink to
    # `/usr/lib/cargo/bin/coreutils/install`. The entry is in a system
    # directory; the file it leads to is not.
    # Same lookup order as `resolve`: the first system directory holding a name wins.
    entries = {} of String => String
    Fluxion::Executor::Sudo::SYSTEM_DIRECTORIES.each do |directory|
      next unless Dir.exists?(directory)
      Dir.each_child(directory) { |name| entries[name] ||= File.join(directory, name) }
    end
    linked = entries.find do |_, path|
      real = File.realpath(path) rescue next
      next if Fluxion::Executor::Sudo::SYSTEM_DIRECTORIES.includes?(File.dirname(real))
      File.info(real).owner_id == "0"
    end
    pending! "no system executable links out of the system directories on this host" unless linked

    name, path = linked
    resolved = Fluxion::Executor::Sudo.resolve(name)
    resolved.should eq(File.realpath(path))
    Fluxion::Executor::Sudo::SYSTEM_DIRECTORIES.includes?(File.dirname(resolved)).should be_false
  end
end

describe "a command that stops at the terminal" do
  # What the kernel does to a command that reads the terminal from outside
  # its foreground group — `sudo` asking for a password inside a script — is
  # stop it, and the rest of its process group with it. `kill -STOP 0` leaves
  # a group in the same state without needing a terminal to do it on;
  # `setsid` gives the command the group of its own that the real binary
  # gives every unprivileged command.
  it "is ended with the reason instead of being waited on until its timeout" do
    pending! "no setsid here to give the command a group" unless Process.find_executable("setsid")
    marker = "41#{Random.rand(100_000..999_999)}"
    runner = Fluxion::Executor::SystemShellRunner.new(nil, terminal_watch: 20.milliseconds)
    started = Time.instant

    result = runner.run(command("setsid", "/bin/sh", "-c", "echo asking; sleep #{marker} & kill -STOP 0",
      timeout: 2.minutes))

    (Time.instant - started).should be < 30.seconds
    result.exit_code.should eq(Fluxion::Executor::SystemShellRunner::TERMINAL_EXIT_CODE)
    result.stderr.should contain("stopped to read from the terminal")
    result.stderr.should contain("sudo: true")
    # What it had printed is still the output, and what it started is gone.
    result.stdout.should contain("asking")
    survivors = runner.run(command("/bin/sh", "-c", "ps -o args 2>/dev/null | grep 'sleep #{marker}' | grep -v grep"))
    survivors.stdout.strip.should eq("")
  end

  it "is not confused with one process somebody stopped on purpose" do
    # `kill -STOP` on a long build, to be continued later. The rest of its
    # group runs on, which a stop at the terminal never leaves; ending it two
    # seconds in "for asking for a password" threw the build away.
    pending! "no setsid here to give the command a group" unless Process.find_executable("setsid")
    runner = Fluxion::Executor::SystemShellRunner.new(nil, terminal_watch: 20.milliseconds)

    result = runner.run(command("setsid", "/bin/sh", "-c",
      "(sleep 0.5; kill -CONT $$) & kill -STOP $$; echo resumed", timeout: 30.seconds))

    result.exit_code.should eq(0)
    result.stdout.should contain("resumed")
  end

  it "is not looked for where there is no terminal to stop at" do
    runner = Fluxion::Executor::SystemShellRunner.new(nil, terminal_watch: nil)

    result = runner.run(command("/bin/sh", "-c", "kill -STOP $$", timeout: 300.milliseconds))

    result.exit_code.should eq(Fluxion::Executor::SystemShellRunner::TIMEOUT_EXIT_CODE)
  end
end

# The real binary starts each command through itself to give it a process
# group (see `ProcessGroup`); the spec runner is not that binary, so `setsid`
# stands in: it too leaves the command leading a group with its own pid.
describe "a command in its own process group" do
  it "takes its children with it when it times out" do
    setsid = Fluxion::Host.resolve_command("setsid")
    pending! "setsid is not installed" unless setsid

    marker = "31#{Random.rand(100_000..999_999)}"
    runner = Fluxion::Executor::SystemShellRunner.new([setsid])
    # A background child, and one that ignores TERM.
    script = "sleep #{marker} & sh -c 'trap \"\" TERM; sleep #{marker}' & sleep #{marker}"

    result = runner.run(command("/bin/sh", "-c", script, timeout: 300.milliseconds))

    result.exit_code.should eq(Fluxion::Executor::SystemShellRunner::TIMEOUT_EXIT_CODE)
    survivors = runner.run(command("/bin/sh", "-c", "ps -o args 2>/dev/null | grep 'sleep #{marker}' | grep -v grep"))
    survivors.stdout.strip.should eq("")
  end

  it "still reports a command that cannot be started" do
    runner = Fluxion::Executor::SystemShellRunner.new(["/usr/bin/env"])
    result = runner.run(command("fluxion-no-such-command"))
    result.exit_code.should eq(127)
    result.stderr.should contain("Failed to start process")
  end

  # `cd repo && ./install.sh`: whether it can start was asked of Fluxion's own
  # directory and PATH, and the answer was no from anywhere but the repo.
  it "starts a relative path from the command's own directory, and a name from its own PATH" do
    directory = File.tempname("fluxion-relative")
    Dir.mkdir_p(directory)
    begin
      File.write(File.join(directory, "go.sh"), "#!/bin/sh\necho started\n")
      File.chmod(File.join(directory, "go.sh"), 0o755)
      runner = Fluxion::Executor::SystemShellRunner.new(["/usr/bin/env"])

      runner.run(command("./go.sh", working_dir: directory)).stdout.should eq("started\n")
      runner.run(command("go.sh", env: {"PATH" => "#{directory}:/usr/bin:/bin"})).stdout.should eq("started\n")
      runner.run(command("./go.sh")).exit_code.should eq(127)
      runner.run(command("go.sh")).exit_code.should eq(127)
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  it "does not group a privileged command" do
    # Its processes are root's: a new group would change nothing about who
    # may signal them, and would take sudo away from the terminal.
    Fluxion::Executor::ProcessGroup.launcher.should be_nil
  end
end

describe Fluxion::Executor::FakeShellRunner do
  it "records what it was asked to run" do
    runner = Fluxion::Executor::FakeShellRunner.new
    runner.run(Fluxion::Executor::Command.new(["dnf", "install", "-y", "git"]))

    runner.ran?("dnf install").should be_true
    runner.argv.first.should eq(["dnf", "install", "-y", "git"])
  end

  it "replays a queued result for a matching command" do
    runner = Fluxion::Executor::FakeShellRunner.new
    runner.on("rpm -q git", 1)

    runner.run(Fluxion::Executor::Command.new(["rpm", "-q", "git"])).exit_code.should eq(1)
    runner.run(Fluxion::Executor::Command.new(["rpm", "-q", "curl"])).exit_code.should eq(0)
  end

  it "replays queued output lines" do
    runner = Fluxion::Executor::FakeShellRunner.new
    runner.output["flatpak list"] = ["com.spotify.Client"]

    lines = [] of String
    runner.run(Fluxion::Executor::Command.new(["flatpak", "list", "--app"])) { |line| lines << line }
    lines.should eq(["com.spotify.Client"])
  end
end
