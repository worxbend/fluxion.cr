require "../spec_helper"

private alias Event = Fluxion::ExecutionEvent
private alias Result = Fluxion::StepResult

private def render(events : Array(Event), stream : Bool = false) : String
  output = IO::Memory.new
  Fluxion::CLI::Style.with_color(false) do
    reporter = Fluxion::CLI::Reporter.new(output, stream)
    events.each { |event| reporter.on_event(event) }
    reporter.close
  end
  output.to_s
end

private def failed_item(message : String, lines : Array(String) = [] of String, exit_code : Int32 = 1) : Array(Event)
  [Event.phase_started("base"), Event.step_started("tools"), Event.item_started("tools", "thing")] +
    lines.map { |line| Event.item_output("tools", "thing", line) } +
    [Event.item_completed("tools", "thing", Result::Failure.new("thing", message, exit_code))]
end

private PROFILE = ProfileHelpers.parse(ProfileHelpers.manifest_phases(<<-YAML, distribution: "arch")).profile
  - name: base
    steps:
      - name: tools
        kind: pacman-packages
        spec:
          packages: [tree, bc, lsof]
  - name: extra
    dependsOn: [base]
    steps:
      - name: more
        kind: pacman-packages
        spec:
          packages: [jq]
  YAML

describe Fluxion::CLI::FailureView do
  it "splits an executor's message into the command and the end of its output" do
    output = (1..30).map { |number| "line #{number}" }.join('\n')
    failure = Result::Failure.new("x", "sudo pacman -S --noconfirm x exited 1: #{output}", 1)
    lines = Fluxion::CLI::Style.with_color(false) { Fluxion::CLI::FailureView.lines(failure) }

    lines.first.should eq("$ sudo pacman -S --noconfirm x")
    lines[1].should eq("… 10 earlier lines are in the run log")
    lines[2].should eq("line 11")
    lines.last.should eq("line 30")
    lines.size.should eq(22)
  end

  it "falls back to the item's live output when the message carries none" do
    failure = Result::Failure.new("x", "make exited 2", 2)
    Fluxion::CLI::FailureView.lines(failure, ["cc: error", "make: *** [all] Error 1"])
      .should eq(["$ make", "cc: error", "make: *** [all] Error 1"])
  end

  it "reads a command whose output starts on the line below it" do
    # What the shell kinds write: the command, then what it printed.
    failure = Result::Failure.new("x", "/bin/bash -c build exited 7\ncc: error\nmake: failed", 7)
    Fluxion::CLI::FailureView.lines(failure).should eq(["$ /bin/bash -c build", "cc: error", "make: failed"])
  end

  it "counts a cut the executor already made once, and sends the reader to the log" do
    kept = (22..41).map { |number| "line #{number}" }
    cut = Fluxion::Executor::FailureOutput.omission(20, 21)
    failure = Result::Failure.new("x", "make exited 2: #{cut}\n#{kept.join('\n')}", 2)

    lines = Fluxion::CLI::FailureView.lines(failure)
    lines.should eq(["$ make", "… 21 earlier lines are in the run log"] + kept)
    # A preview has no log to point at.
    Fluxion::CLI::FailureView.lines(failure, logged: false)[1].should eq("… 21 earlier lines omitted")
  end

  it "keeps what the executor said before the output it quotes" do
    kept = (1..20).map { |number| "line #{number}" }
    cut = Fluxion::Executor::FailureOutput.omission(20, 5)
    failure = Result::Failure.new("x", "sleep 9 exited 124: timed out after 5s\n#{cut}\n#{kept.join('\n')}", 124)

    Fluxion::CLI::FailureView.lines(failure)
      .should eq(["$ sleep 9", "timed out after 5s", "… 5 earlier lines are in the run log"] + kept)
  end

  it "prints a message that names no command as it is" do
    failure = Result::Failure.new("x", "explicit confirmation required; re-run with --yes", 2)
    Fluxion::CLI::FailureView.lines(failure).should eq(["explicit confirmation required; re-run with --yes"])
  end
end

describe Fluxion::Executor::FailureOutput do
  timed_out = ->(output : String) do
    Fluxion::ProcessResult.new(124, output, "Process timed out after 00:30:00")
  end

  it "gives the end of the output along with how the runner ended the command" do
    # The runner's sentence was all a timed-out item failed with.
    Fluxion::Executor::FailureOutput.of(timed_out.call("Cloning into 'big'...\nReceiving objects:  41%\n"))
      .should eq("Process timed out after 00:30:00\nCloning into 'big'...\nReceiving objects:  41%")
  end

  it "keeps the runner's sentence when the output is cut" do
    output = (1..25).join('\n') { |number| "line #{number}" }
    message = Fluxion::Executor::FailureOutput.of(timed_out.call(output))

    message.lines.first.should eq("Process timed out after 00:30:00")
    message.lines[1].should eq(Fluxion::Executor::FailureOutput.omission(20, 5))
    message.lines.last.should eq("line 25")

    # ...and so does what is printed under the failed item.
    shown = Fluxion::CLI::FailureView.lines(Result::Failure.new("big", "git clone big exited 124: #{message}", 124))
    shown.first(3).should eq(["$ git clone big", "Process timed out after 00:30:00", "… 5 earlier lines are in the run log"])
    shown.last.should eq("line 25")
  end

  it "is the output alone for a command that ended by itself" do
    Fluxion::Executor::FailureOutput.of(Fluxion::ProcessResult.new(1, "error: target not found: jq\n"))
      .should eq("error: target not found: jq")
    Fluxion::Executor::FailureOutput.of(timed_out.call("")).should eq("Process timed out after 00:30:00")
  end
end

describe Fluxion::CLI::Reporter do
  it "shows the failing command, its exit code and the end of its output without any flag" do
    noise = (1..40).map { |number| "noise #{number}" }
    text = render(failed_item("/bin/bash -lc build exited 7: #{noise.join('\n')}", noise, 7))

    text.should match(/thing \.\.\. \S+ failed \(exit 7\)/)
    text.should contain("$ /bin/bash -lc build")
    text.should contain("noise 40")
    text.should_not match(/noise 5$/m)
    text.should contain("earlier lines are in the run log")
  end

  it "names the item again when a notice has ended its line" do
    text = render([
      Event.phase_started("base"), Event.step_started("tools"), Event.item_started("tools", "tree"),
      Event.item_output("tools", "tree", "installing 3 together exited 1; installing one at a time"),
      Event.item_completed("tools", "tree", Result::Failure.new("tree", "pacman exited 1", 1)),
    ])

    text.should match(/^ +\S+ tree \.\.\. $/m)
    text.should match(/^ +\S+ tree \.\.\. \S+ failed \(exit 1\)$/m)
  end

  it "keeps a successful item to one line" do
    text = render([
      Event.phase_started("base"), Event.step_started("tools"), Event.item_started("tools", "tree"),
      Event.item_output("tools", "tree", "resolving dependencies..."),
      Event.item_completed("tools", "tree", Result::Success.new("tree")),
      Event.phase_completed("base"),
    ])

    text.should_not contain("resolving dependencies")
    text.lines.count(&.includes?("tree")).should eq(1)
  end

  it "always shows a lock wait, which otherwise looks like a hung run" do
    # The line is the lock-waiting runner's own, produced here rather than
    # copied, so a change to its wording fails this example.
    inner = Fluxion::Executor::FakeShellRunner.new
      .on("pacman", Fluxion::ProcessResult.new(1, "error: unable to lock database"))
    waiting = Fluxion::Executor::LockWaitingRunner.new(inner, budget: 5.seconds, pause: ->(_span : Time::Span) { nil })
    notices = [] of String
    waiting.run(Fluxion::Executor::Command.new(%w[sudo pacman -S tree])) { |line| notices << line }
    notices.should_not be_empty

    events = [Event.phase_started("base"), Event.step_started("tools"), Event.item_started("tools", "tree")] +
             notices.map { |line| Event.item_output("tools", "tree", line) }
    render(events).should contain("pacman is locked by another process")
  end

  it "always shows why pacman was run a second time, with different arguments" do
    Fluxion::Executor::PackagesExecutor::STALE_SYNC_NOTICE.should match(Fluxion::CLI::Reporter::NOTICE)
    Fluxion::Executor::PacmanLock::STALE_MESSAGE.should match(Fluxion::CLI::Reporter::NOTICE)

    text = render([
      Event.phase_started("base"), Event.step_started("tools"), Event.item_started("tools", "tree"),
      Event.item_output("tools", "tree", "resolving dependencies..."),
      Event.item_output("tools", "tree", Fluxion::Executor::PackagesExecutor::STALE_SYNC_NOTICE),
      Event.item_completed("tools", "tree", Result::Success.new("tree")),
    ])

    text.should contain("refreshing, upgrading and installing in one transaction (pacman -Syu)")
    text.should_not contain("resolving dependencies")
  end

  it "prints each command of a preview on a line of its own" do
    # Joined, `mkdir -p /etc/app write /etc/app/conf content` read as one
    # command, with `write` an argument to mkdir.
    text = render([
      Event.phase_started("base"), Event.step_started("files"), Event.item_started("files", "/etc/app/conf"),
      Event.item_completed("files", "/etc/app/conf",
        Result::DryRun.new("/etc/app/conf", [%w[mkdir -p /etc/app], %w[write /etc/app/conf content]])),
    ])

    text.should match(/^ +\$ mkdir -p \/etc\/app$/m)
    text.should match(/^ +\$ write \/etc\/app\/conf content$/m)
  end

  it "says a phase has nothing in it instead of printing an empty one" do
    text = render([Event.phase_started("base"), Event.phase_completed("base")])
    text.should contain("[SKIP] base has no steps for this host")
    text.should_not contain("[PHASE]")
    text.should_not contain("[DONE]")
  end

  it "repeats only the command under a failure when the output was already streamed" do
    text = render(failed_item("make exited 2: boom", ["boom"], 2), stream: true)
    text.scan("boom").size.should eq(1)
    text.should contain("$ make")
  end
end

describe Fluxion::CLI::RunCounts do
  it "counts a converged run as unchanged, not as nothing" do
    # Every item is offered to its probe and found in place: no phase is
    # passed over whole, so each one is an event of its own.
    record = Fluxion::CLI::RunRecord.new
    summary = Fluxion::Executor::RunSummary.new
    record.on_event(Event.phase_started("base"))
    %w[git tree].each do |name|
      result = Result::Skipped.new(name, "installed (probe)")
      summary.record(result)
      record.on_event(Event.item_completed("tools", name, result))
    end
    record.on_event(Event.phase_completed("base"))

    counts = Fluxion::CLI::RunCounts.from(summary, record, PROFILE)
    counts.changed.should eq(0)
    counts.unchanged.should eq(2)
    counts.skipped.should eq(0)
    counts.failed.should eq(0)
  end

  it "counts what was left out as skipped, whatever the reason reads like" do
    # A guard, a checkpoint a failure kept the run from, a unit that cannot
    # be started here: none of them is the host being as declared.
    record = Fluxion::CLI::RunRecord.new
    summary = Fluxion::Executor::RunSummary.new
    ["when.commands needs cargo", "checkpoint not reached: an earlier step of this phase failed"].each_with_index do |reason, index|
      result = Result::Skipped.left_out("item-#{index}", reason)
      summary.record(result)
      record.on_event(Event.item_completed("tools", result.item, result))
    end

    counts = Fluxion::CLI::RunCounts.from(summary, record, PROFILE)
    {counts.unchanged, counts.skipped}.should eq({0, 2})
  end

  it "sorts outcomes into changed, unchanged, skipped and failed" do
    record = Fluxion::CLI::RunRecord.new
    summary = Fluxion::Executor::RunSummary.new
    results = [
      Result::Success.new("tree"),
      Result::Skipped.new("bc", "installed (probe: 1.07)"),
      Result::Skipped.left_out("lsof", "when.none of [nvidia-smi] is on PATH"),
      Result::Failure.new("jq", "boom", 1),
    ] of Result
    record.on_event(Event.phase_started("base"))
    results.each do |result|
      summary.record(result)
      record.on_event(Event.item_completed("tools", result.item, result))
    end

    counts = Fluxion::CLI::RunCounts.from(summary, record, PROFILE)
    {counts.changed, counts.unchanged, counts.skipped, counts.failed}.should eq({1, 1, 1, 1})
    record.items.map(&.category).should eq(%w[changed unchanged skipped failed])
    record.items.first.phase.should eq("base")
  end
end

describe Fluxion::CLI::RunReport do
  it "repeats what a checkpoint asked for, once the interface that showed it has closed" do
    record = Fluxion::CLI::RunRecord.new
    summary = Fluxion::Executor::RunSummary.new
    paused = Result::Paused.new("relogin", "Log out and back in, then run fluxion again.", 75)
    summary.record(paused)
    record.on_event(Event.item_completed("relogin", "relogin", paused))
    counts = Fluxion::CLI::RunCounts.from(summary, record, PROFILE)
    report = Fluxion::CLI::RunReport.new(summary, counts, record, nil, false)

    after_tui = IO::Memory.new
    plain = IO::Memory.new
    Fluxion::CLI::Style.with_color(false) do
      report.print(after_tui, details: true)
      report.print(plain)
    end

    after_tui.to_s.should contain("Paused at relogin\n  Log out and back in, then run fluxion again.\n")
    # The plain reporter has already printed it under the item.
    plain.to_s.should_not contain("Log out and back in")
  end

  it "prints every category, the failed items, and the log path when something failed" do
    record = Fluxion::CLI::RunRecord.new
    summary = Fluxion::Executor::RunSummary.new
    failure = Result::Failure.new("jq", "sudo pacman -S jq exited 1: error: target not found: jq", 1)
    summary.record(failure)
    summary.failed_phases << "base"
    summary.blocked_phases << "extra"
    record.on_event(Event.item_completed("tools", "jq", failure))
    counts = Fluxion::CLI::RunCounts.from(summary, record, PROFILE)

    output = IO::Memory.new
    Fluxion::CLI::Style.with_color(false) do
      Fluxion::CLI::RunReport.new(summary, counts, record, "/state/runs/x.log", false).print(output, details: true)
    end
    text = output.to_s

    text.should contain("Summary: 0 changed · 0 unchanged · 0 skipped · 1 failed")
    text.should contain("Failed items:")
    text.should contain("tools/jq (exit 1)")
    # `details` is what the TUI path asks for: nothing was printed inline.
    text.should contain("$ sudo pacman -S jq")
    text.should contain("error: target not found: jq")
    text.should contain("Failed phases: base")
    text.should contain("Blocked phases: extra")
    text.should contain("Log: /state/runs/x.log")
  end

  describe "after the terminal UI, for a run that stopped part-way" do
    report = ->(events : Array(Event), next_phase : String?, details : Bool) do
      record = Fluxion::CLI::RunRecord.new
      summary = Fluxion::Executor::RunSummary.new
      summary.next_phase = next_phase
      events.each do |event|
        record.on_event(event)
        event.result.try { |result| summary.record(result) }
        summary.logout_required = true if event.kind.restart_required?
      end
      counts = Fluxion::CLI::RunCounts.from(summary, record, PROFILE)

      output = IO::Memory.new
      Fluxion::CLI::Style.with_color(false) do
        Fluxion::CLI::RunReport.new(summary, counts, record, "/state/runs/x.log", false)
          .print(output, details: details)
      end
      output.to_s
    end

    checkpoint = [Event.item_completed("relogin", "relogin",
      Result::Paused.new("relogin", "Groups changed. Log out and back in."))]

    it "repeats what a checkpoint asked for, and names the log" do
      # The message was one row of a tree that closed with the screen; what
      # was left said "1 paused" and how to resume, not what to do first.
      text = report.call(checkpoint, nil, true)

      text.should contain("Summary: 0 changed · 0 unchanged · 0 skipped · 0 failed · 1 paused")
      text.should contain("Paused at relogin\n  Groups changed. Log out and back in.")
      text.should contain("Log: /state/runs/x.log")
    end

    it "repeats a phase's request to log out" do
      text = report.call([Event.restart_required("groups", "Log out for the docker group.\nThen run again.")], nil, true)

      text.should contain("Restart required\n  Log out for the docker group.\n  Then run again.")
      text.should contain("Log: /state/runs/x.log")
    end

    it "says where a cancelled run stopped" do
      text = report.call([Event.cancelled("desktop", "desktop")], "desktop", true)

      text.should contain("Stopped at your request; state was saved\n  Next phase: desktop")
      text.should contain("Log: /state/runs/x.log")
    end

    it "says none of it twice in plain mode, where the reporter already has" do
      text = report.call(checkpoint, nil, false)

      text.should_not contain("Paused at")
      text.should_not contain("Log:")
    end
  end

  it "keeps the log path to itself after a clean run, and counts a preview as would run" do
    record = Fluxion::CLI::RunRecord.new
    summary = Fluxion::Executor::RunSummary.new
    summary.record(Result::DryRun.new("tree", %w[sudo pacman -S tree]))
    counts = Fluxion::CLI::RunCounts.from(summary, record, PROFILE)

    output = IO::Memory.new
    Fluxion::CLI::Style.with_color(false) do
      Fluxion::CLI::RunReport.new(summary, counts, record, "/state/runs/x.log", true).print(output)
    end
    output.to_s.should contain("Summary: 1 would run · 0 unchanged · 0 skipped · 0 failed")
    output.to_s.should_not contain("Log:")
  end
end

describe Fluxion::CLI::RunLog do
  it "records every line a command printed, and each outcome with its exit code" do
    CliHelpers.in_directory do |directory|
      root = File.join(directory, "runs")
      log = Fluxion::CLI::RunLog.open("my profile", {"config" => "/p.yaml"}, root).not_nil!
      failed_item("make exited 2: boom", ["compiling", "boom"], 2).each { |event| log.on_event(event) }
      counts = Fluxion::CLI::RunCounts.new(0, 0, 0, 1, 0, 0, 0)
      log.finish(counts, Fluxion::CLI::ExitCode::ExternalDependencyError)

      body = File.read(log.path)
      body.should contain("# profile: my profile")
      body.should contain("# config: /p.yaml")
      body.should contain("| compiling")
      body.should contain("item tools/thing: FAILED (exit 2)")
      body.should contain("! make exited 2: boom")
      body.should contain("# exit code: 5")
      File.basename(log.path).should contain("my-profile")
      File.info(log.path).permissions.value.should eq(0o600)
      File.info(root).permissions.value.should eq(0o700)
    end
  end

  it "returns nil instead of failing the run when the directory cannot be written" do
    CliHelpers.in_directory do |directory|
      blocker = File.join(directory, "file")
      File.write(blocker, "")
      Fluxion::CLI::RunLog.open("p", {} of String => String, File.join(blocker, "runs")).should be_nil
    end
  end

  it "keeps only the newest logs" do
    CliHelpers.in_directory do |directory|
      5.times { |index| File.write(File.join(directory, "2026010#{index}T000000Z-p-1.log"), "") }
      Fluxion::CLI::RunLog.prune(directory, keep: 2)
      Dir.children(directory).sort!.should eq(%w[20260103T000000Z-p-1.log 20260104T000000Z-p-1.log])
    end
  end
end

describe Fluxion::CLI::RunJson::EventStream do
  it "writes one JSON object per event, with the item's outcome on completion" do
    output = IO::Memory.new
    stream = Fluxion::CLI::RunJson::EventStream.new(output)
    failed_item("make exited 2: boom", ["boom"], 2).each { |event| stream.on_event(event) }

    events = output.to_s.lines.map { |line| JSON.parse(line) }
    events.map(&.["event"].as_s).should eq(%w[phase-started step-started item-started item-output item-completed])
    events[3]["line"].should eq("boom")
    events[4]["phase"].should eq("base")
    events[4]["result"].should eq("failed")
    events[4]["exitCode"].should eq(2)
  end
end
