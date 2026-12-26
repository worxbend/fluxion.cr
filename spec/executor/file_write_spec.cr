require "../spec_helper"

# `file-writes` puts content the profile declares at a path on the host, and
# `execute` had no coverage at all — not the inline path, not the copy-from-
# source path, not the mode it lands with, and not the missing-source failure.
# Every one of those decides what ends up on disk.
private def with_directory(& : String ->) : Nil
  directory = File.tempname("fluxion-file-write-spec")
  Dir.mkdir_p(directory)
  begin
    yield directory
  ensure
    FileUtils.rm_rf(directory) rescue nil
  end
end

private def write_step(*files : Fluxion::FileWriteItem) : Fluxion::FileWriteStep
  Fluxion::FileWriteStep.new("files", files.to_a)
end

private def execute(step : Fluxion::FileWriteStep,
                    runner = Fluxion::Executor::FakeShellRunner.new) : Fluxion::StepResult
  executor = Fluxion::Executor::FileWriteExecutor.new
  executor.execute(step, executor.items(step).first, runner) { }
end

# Notes the mode of the file `sudo install` is given, at the moment it is given.
private class ModeRecordingRunner < Fluxion::Executor::FakeShellRunner
  getter source : String?
  getter source_mode : Int32?

  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    if command.argv[1]? == "install"
      @source = path = command.argv[-2]
      @source_mode = File.info(path).permissions.value.to_i32 & 0o777
    end
    super(command) { |line| sink.call(line) }
  end
end

private def probe_file(file : Fluxion::FileWriteItem) : Fluxion::InstallationStatus
  step = write_step(file)
  item = Fluxion::Executor::FileWriteExecutor.new.items(step).first
  Fluxion::Executor::ProbeRegistry.default.probe(item, Fluxion::Executor::FakeShellRunner.new)
end

describe Fluxion::Executor::FileWriteProbe do
  it "reports a file with the declared content and mode as installed" do
    with_directory do |directory|
      destination = File.join(directory, "motd")
      File.write(destination, "hello\n")
      File.chmod(destination, 0o640)

      probe_file(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n", mode: "0640"))
        .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    end
  end

  it "reports edited content as drift, not as installed" do
    with_directory do |directory|
      # The probe used to ask only whether the path existed, so `status` called
      # a hand-edited file installed and `apply --re-probe` skipped it.
      destination = File.join(directory, "motd")
      File.write(destination, "edited\n")

      status = probe_file(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n"))

      status.should be_a(Fluxion::InstallationStatus::NotInstalled)
      status.to_s.should eq("drifted: content differs")
    end
  end

  it "reports a changed mode, naming both" do
    with_directory do |directory|
      destination = File.join(directory, "motd")
      File.write(destination, "hello\n")
      File.chmod(destination, 0o666)

      probe_file(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n", mode: "0644"))
        .to_s.should eq("drifted: mode is 0666, want 0644")
    end
  end

  it "does not hold a file to a mode or owner the item never named" do
    with_directory do |directory|
      destination = File.join(directory, "motd")
      File.write(destination, "hello\n")
      File.chmod(destination, 0o600)

      probe_file(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n"))
        .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    end
  end

  it "reports a wrong owner" do
    with_directory do |directory|
      destination = File.join(directory, "motd")
      File.write(destination, "hello\n")

      probe_file(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n", owner: "fluxion-nobody"))
        .to_s.should match(/\Adrifted: owner is .+, want fluxion-nobody\z/)
    end
  end

  describe "a file only root can read" do
    unreadable = ->(directory : String, mode : String?) do
      destination = File.join(directory, "secret.conf")
      File.write(destination, "token=1\n")
      File.chmod(destination, 0o000)
      step = write_step(Fluxion::FileWriteItem.new(name: "secret", destination: destination,
        content: "token=1\n", mode: mode))
      Fluxion::Executor::FileWriteExecutor.new.items(step).first
    end

    it "is not compared through sudo unless the run holds a credential: it says only root can tell" do
      # `sudo -n sha256sum` from `status`, `dry-run` and the password
      # preflight failed on any account that needs a password, and was
      # logged by sudo each time.
      pending! "root reads everything" if Fluxion::Host.root?
      with_directory do |directory|
        runner = Fluxion::Executor::FakeShellRunner.new
        status = Fluxion::Executor::FileWriteProbe.new.probe(unreadable.call(directory, nil), runner)

        status.as(Fluxion::InstallationStatus::Unknown).needs_root?.should be_true
        runner.commands.should be_empty
      end
    end

    it "is compared through sudo once the run says it may" do
      pending! "root reads everything" if Fluxion::Host.root?
      with_directory do |directory|
        runner = Fluxion::Executor::FakeShellRunner.new
          .on("sha256sum", 0, "#{Digest::SHA256.hexdigest("token=1\n")}  secret.conf\n")
        probe = Fluxion::Executor::FileWriteProbe.new
        probe.privileged = true

        probe.probe(unreadable.call(directory, nil), runner).installed?.should be_true
        runner.ran?("sha256sum").should be_true
      end
    end

    it "still reports what can be seen without reading it" do
      pending! "root reads everything" if Fluxion::Host.root?
      with_directory do |directory|
        runner = Fluxion::Executor::FakeShellRunner.new
        status = Fluxion::Executor::FileWriteProbe.new.probe(unreadable.call(directory, "0600"), runner)

        status.to_s.should eq("drifted: mode is 0000, want 0600")
        runner.commands.should be_empty
      end
    end
  end

  it "reports a missing file as not installed" do
    with_directory do |directory|
      probe_file(Fluxion::FileWriteItem.new(
        name: "motd", destination: File.join(directory, "motd"), content: "hello\n"))
        .to_s.should eq("not installed")
    end
  end

  it "compares against the bytes of a source file" do
    with_directory do |directory|
      source = File.join(directory, "template")
      destination = File.join(directory, "copied")
      File.write(source, "v2\n")
      File.write(destination, "v1\n")

      probe_file(Fluxion::FileWriteItem.new(name: "copied", destination: destination, source: source))
        .should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end

  it "says it cannot tell when the source is gone" do
    with_directory do |directory|
      destination = File.join(directory, "copied")
      File.write(destination, "v1\n")

      probe_file(Fluxion::FileWriteItem.new(
        name: "copied", destination: destination, source: File.join(directory, "absent")))
        .should be_a(Fluxion::InstallationStatus::Unknown)
    end
  end
end

describe Fluxion::Executor::FileWriteExecutor do
  it "writes inline content at the declared mode" do
    with_directory do |directory|
      destination = File.join(directory, "motd")
      step = write_step(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n", mode: "0640"))

      execute(step).should be_a(Fluxion::StepResult::Success)

      File.read(destination).should eq("hello\n")
      (File.info(destination).permissions.value & 0o777).should eq(0o640)
    end
  end

  it "gives a new file 0644 when the item names no mode" do
    with_directory do |directory|
      destination = File.join(directory, "motd")
      step = write_step(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n"))

      execute(step)

      (File.info(destination).permissions.value & 0o777).should eq(0o644)
    end
  end

  it "copies the contents of a source file when one is named instead" do
    with_directory do |directory|
      source = File.join(directory, "template")
      destination = File.join(directory, "copied")
      File.write(source, "from a file\n")

      execute(write_step(Fluxion::FileWriteItem.new(
        name: "copied", destination: destination, source: source)))

      File.read(destination).should eq("from a file\n")
    end
  end

  it "replaces an existing file rather than appending to it" do
    with_directory do |directory|
      destination = File.join(directory, "motd")
      File.write(destination, "old content that must not survive\n")

      execute(write_step(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "new\n")))

      File.read(destination).should eq("new\n")
    end
  end

  it "fails without writing anything when the source file is missing" do
    with_directory do |directory|
      destination = File.join(directory, "copied")
      step = write_step(Fluxion::FileWriteItem.new(
        name: "copied", destination: destination,
        source: File.join(directory, "absent")))

      result = execute(step)

      result.should be_a(Fluxion::StepResult::Failure)
      result.as(Fluxion::StepResult::Failure).error_message.should contain("source file not found")
      File.exists?(destination).should be_false
    end
  end

  it "creates the directories a destination is missing" do
    with_directory do |directory|
      # ~/.config/<app>/ does not exist on the machine a bootstrap profile is
      # for, so refusing here failed the most ordinary dotfile target there is.
      destination = File.join(directory, "app", "conf.d", "file")
      step = write_step(Fluxion::FileWriteItem.new(
        name: "nested", destination: destination, content: "hello\n"))

      execute(step).should be_a(Fluxion::StepResult::Success)

      File.read(destination).should eq("hello\n")
    end
  end

  it "previews the directory it would create" do
    with_directory do |directory|
      destination = File.join(directory, "app", "file")
      step = write_step(Fluxion::FileWriteItem.new(
        name: "nested", destination: destination, content: "hello\n"))
      executor = Fluxion::Executor::FileWriteExecutor.new

      preview = executor.commands(step, executor.items(step).first).map(&.argv)

      preview.first.should eq(["mkdir", "-p", File.join(directory, "app")])
    end
  end

  it "leaves a file that is already as declared completely alone" do
    with_directory do |directory|
      # Same bytes, same mode: no rename, so the inode and the mtime survive
      # and nothing watching the file sees a change that did not happen.
      destination = File.join(directory, "motd")
      File.write(destination, "hello\n", perm: 0o640)
      File.chmod(destination, 0o640)
      File.touch(destination, Time.utc(2020, 1, 1))
      step = write_step(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n", mode: "0640"))

      execute(step).should be_a(Fluxion::StepResult::Success)

      File.info(destination).modification_time.should eq(Time.utc(2020, 1, 1))
      Dir.children(directory).should eq(["motd"])
    end
  end

  it "corrects a wrong mode without rewriting the content" do
    with_directory do |directory|
      destination = File.join(directory, "motd")
      File.write(destination, "hello\n")
      File.chmod(destination, 0o666)
      File.touch(destination, Time.utc(2020, 1, 1))
      runner = Fluxion::Executor::SystemShellRunner.new

      execute(write_step(Fluxion::FileWriteItem.new(
        name: "motd", destination: destination, content: "hello\n", mode: "0600")), runner)

      (File.info(destination).permissions.value & 0o777).should eq(0o600)
      File.info(destination).modification_time.should eq(Time.utc(2020, 1, 1))
    end
  end

  it "keeps an existing file's mode when the item names none" do
    with_directory do |directory|
      # Forcing 0644 here made every rewrite of a private file world-readable.
      destination = File.join(directory, "private")
      File.write(destination, "old\n")
      File.chmod(destination, 0o600)

      execute(write_step(Fluxion::FileWriteItem.new(
        name: "private", destination: destination, content: "new\n")))

      File.read(destination).should eq("new\n")
      (File.info(destination).permissions.value & 0o777).should eq(0o600)
    end
  end

  it "keeps the replaced file when asked for a backup" do
    with_directory do |directory|
      destination = File.join(directory, "conf")
      File.write(destination, "old\n")

      execute(write_step(Fluxion::FileWriteItem.new(
        name: "conf", destination: destination, content: "new\n", backup: true)))

      File.read(destination).should eq("new\n")
      File.read(destination + ".fluxion-bak").should eq("old\n")
    end
  end

  # What is written there is parsed by visudo first: one syntax error in any
  # of these files stops sudo for everyone.
  it "knows which destinations sudo reads as policy" do
    writer = Fluxion::Executor::FileWriter
    writer.sudoers?("/etc/sudoers").should be_true
    writer.sudoers?("/etc/sudoers.d/10-wheel").should be_true
    writer.sudoers?("/etc/sudoers.d/../sudoers.d/10-wheel").should be_true
    writer.sudoers?("/etc/sudoers.d/../motd").should be_false
    writer.sudoers?("/etc/sudoers.conf").should be_false
    writer.sudoers?("/home/me/etc/sudoers").should be_false
  end

  it "replaces a root-owned destination by staging beside it and renaming" do
    # `install` straight onto the destination truncates and rewrites it, so a
    # reader could catch /etc/pacman.conf half-written. /etc is root's and
    # the fake runner writes nothing, so only the argv is under test.
    next if Fluxion::Host.root?
    destination = "/etc/fluxion-spec-#{Random::Secure.hex(4)}.conf"
    runner = Fluxion::Executor::FakeShellRunner.new

    execute(write_step(Fluxion::FileWriteItem.new(
      name: "conf", destination: destination, content: "x\n", mode: "0600")), runner)

    install, move = runner.argv
    install[0, 8].should eq(["sudo", "install", "-m", "0600", "-o", "root", "-g", "root"])
    staged = install.last
    staged.should start_with("#{destination}.fluxion-")
    move.should eq(["sudo", "mv", "-f", "-T", "--", staged, destination])
  end

  it "hands sudo a private copy of the content, and removes it" do
    next if Fluxion::Host.root?
    destination = "/etc/fluxion-spec-#{Random::Secure.hex(4)}.key"
    runner = ModeRecordingRunner.new

    execute(write_step(Fluxion::FileWriteItem.new(
      name: "key", destination: destination, content: "secret\n", mode: "0600")), runner)

    # 0600 while it sat in the shared temporary directory, whatever the umask.
    runner.source_mode.should eq(0o600)
    File.exists?(runner.source.not_nil!).should be_false
  end

  it "fails without writing anything when the source is a directory" do
    with_directory do |directory|
      # `File.exists?` answers true for a directory, and `File.read` on one
      # raises `IO::Error` — an error outside Fluxion's own set, so it used to
      # escape the per-item boundary and abort the whole run instead of failing
      # this one file.
      source = File.join(directory, "tree")
      Dir.mkdir_p(source)
      destination = File.join(directory, "copied")

      result = execute(write_step(Fluxion::FileWriteItem.new(
        name: "copied", destination: destination, source: source)))

      result.should be_a(Fluxion::StepResult::Failure)
      result.as(Fluxion::StepResult::Failure)
        .error_message.should contain("source is not a regular file")
      File.exists?(destination).should be_false
    end
  end

  it "still copies through a symlink that points at a regular file" do
    with_directory do |directory|
      # The file-type check has to follow symlinks the way `File.read` does,
      # otherwise refusing "not a regular file" would break a perfectly ordinary
      # dotfiles layout where the named source is a link.
      target = File.join(directory, "template")
      link = File.join(directory, "link")
      destination = File.join(directory, "copied")
      File.write(target, "from a link\n")
      File.symlink(target, link)

      execute(write_step(Fluxion::FileWriteItem.new(
        name: "copied", destination: destination, source: link)))

      File.read(destination).should eq("from a link\n")
    end
  end
end
