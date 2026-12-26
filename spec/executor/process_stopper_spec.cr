require "../spec_helper"

# Starts `sh -c SCRIPT` and waits until it has started `children` processes.
private def started(script : String, children : Int32) : Process
  process = Process.new("/bin/sh", ["-c", script], output: Process::Redirect::Close, error: Process::Redirect::Close)
  deadline = Time.instant + 5.seconds
  until Fluxion::Executor::ProcessTree.of(process.pid).members.size > children || Time.instant > deadline
    sleep 10.milliseconds
  end
  process
end

private def reap(process : Process) : Nil
  spawn { process.wait rescue nil }
end

describe Fluxion::Executor::ProcessTree do
  it "finds a process and everything it started, parents first" do
    process = started("/bin/sleep 61 & /bin/sleep 62; true", children: 2)
    reap(process)
    tree = Fluxion::Executor::ProcessTree.of(process.pid)

    tree.members.first.pid.should eq(process.pid)
    tree.members.size.should eq(3)
    tree.gone?.should be_false
  ensure
    tree.try(&.signal(Signal::KILL))
  end

  it "is empty, and gone, for a pid that is not running" do
    process = Process.new("/bin/true")
    process.wait
    tree = Fluxion::Executor::ProcessTree.of(process.pid)

    tree.members.should be_empty
    tree.gone?.should be_true
  end

  it "counts a member as gone once it has exited, without waiting for its parent to reap it" do
    process = Process.new("/bin/sleep", ["63"])
    tree = Fluxion::Executor::ProcessTree.of(process.pid)

    tree.signal(Signal::KILL).should be_empty
    # Not reaped yet: a zombie, which will never run again.
    deadline = Time.instant + 5.seconds
    until tree.gone? || Time.instant > deadline
      sleep 10.milliseconds
    end
    tree.gone?.should be_true
  ensure
    process.try(&.wait)
  end
end

describe Fluxion::Executor::ProcessStopper do
  it "stops a script together with the children it is waiting on" do
    process = started("/bin/sleep 64; true", children: 1)
    reap(process)
    tree = Fluxion::Executor::ProcessTree.of(process.pid)

    survivors = Fluxion::Executor::ProcessStopper.new(tree).stop

    survivors.should be_empty
    tree.gone?.should be_true
  end

  it "goes on to SIGTERM for a background job, which a shell starts with SIGINT ignored" do
    process = started("/bin/sleep 65 & wait", children: 1)
    reap(process)
    tree = Fluxion::Executor::ProcessTree.of(process.pid)
    background = tree.members.last.pid

    started_at = Time.instant
    survivors = Fluxion::Executor::ProcessStopper.new(tree, interrupt_grace: 200.milliseconds).stop
    took = Time.instant - started_at

    survivors.should be_empty
    # The stopper counts a process that has exited as gone; its pid lasts until
    # whoever inherited the orphan reaps it, which is a moment later.
    deadline = Time.instant + 5.seconds
    while Process.exists?(background) && Time.instant < deadline
      sleep 10.milliseconds
    end
    Process.exists?(background).should be_false
    # It was the second request that did it, after the first one's grace.
    took.should be >= 200.milliseconds
  end

  it "kills what ignores both requests" do
    process = started("trap '' INT TERM; /bin/sleep 66 & wait", children: 1)
    reap(process)
    tree = Fluxion::Executor::ProcessTree.of(process.pid)

    survivors = Fluxion::Executor::ProcessStopper.new(tree,
      interrupt_grace: 100.milliseconds, terminate_grace: 100.milliseconds).stop

    survivors.should be_empty
    tree.gone?.should be_true
  end

  it "gives a package manager far longer to finish the package it is on" do
    long = Fluxion::Executor::ProcessStopper::TRANSACTION_GRACE
    short = Fluxion::Executor::ProcessStopper::INTERRUPT_GRACE
    grace = ->(argv : Array(String)) { Fluxion::Executor::ProcessStopper.interrupt_grace(argv) }

    grace.call(["sudo", "pacman", "-S", "tree"]).should eq(long)
    grace.call(["/usr/bin/sudo", "-n", "--", "/usr/bin/pacman", "-Syu"]).should eq(long)
    grace.call(["paru", "-S", "yay-bin"]).should eq(long)
    grace.call(["bash", "-lc", "make"]).should eq(short)
  end
end
