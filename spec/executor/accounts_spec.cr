require "../spec_helper"

# The account kinds: whose account, and what `status` can say about it.
private def shell_item(shell : String) : Fluxion::StepItem
  step = Fluxion::DefaultShellStep.new("login-shell", shell)
  Fluxion::StepItem.new(step.name, shell, Fluxion::ItemType::DefaultShell, step: step)
end

private def passwd_runner(shell : String) : Fluxion::Executor::FakeShellRunner
  Fluxion::Executor::FakeShellRunner.new
    .on("getent passwd", 0, "me:x:1000:1000::/home/me:#{shell}\n")
end

private def with_env(values : Hash(String, String?), &) : Nil
  saved = values.keys.to_h { |name| {name, ENV[name]?} }
  values.each { |name, value| value ? (ENV[name] = value) : ENV.delete(name) }
  begin
    yield
  ensure
    saved.each { |name, value| value ? (ENV[name] = value) : ENV.delete(name) }
  end
end

describe Fluxion::Host do
  describe ".target_user" do
    it "uses the configured user when there is one" do
      Fluxion::Host.target_user("alice").should eq("alice")
    end

    it "finds the account by uid when USER and LOGNAME are not set" do
      # `docker exec --user`, systemd services and cron set neither. This used
      # to answer "", which became `usermod -aG docker ""`.
      next if Fluxion::Host.root?
      with_env({"USER" => nil, "LOGNAME" => nil}) do
        Fluxion::Host.target_user.should eq(`id -un`.strip)
        Fluxion::Host.target_user.should_not be_empty
      end
    end

    it "believes the uid over a USER that names someone else" do
      next if Fluxion::Host.root?
      with_env({"USER" => "somebody-else"}) do
        Fluxion::Host.target_user.should eq(`id -un`.strip)
      end
    end
  end
end

describe Fluxion::Executor::DefaultShellProbe do
  it "reports the shell the account has when it is another one" do
    status = Fluxion::Executor::DefaultShellProbe.new.probe(shell_item("/usr/bin/zsh"), passwd_runner("/bin/bash"))

    status.to_s.should eq("drifted: is /bin/bash, want /usr/bin/zsh")
  end

  it "asks about the account it runs as, never an empty name" do
    runner = passwd_runner("/bin/sh")

    Fluxion::Executor::DefaultShellProbe.new.probe(shell_item("/bin/sh"), runner)

    runner.argv.first.last.should_not be_empty
  end

  it "takes the same file reached through a symlinked directory as the same shell" do
    # /bin -> /usr/bin on Arch and Fedora.
    directory = File.tempname("fluxion-shell-spec")
    Dir.mkdir_p(File.join(directory, "usr", "bin"))
    begin
      File.write(File.join(directory, "usr", "bin", "zsh"), "")
      File.symlink(File.join(directory, "usr", "bin"), File.join(directory, "bin"))
      wanted = File.join(directory, "usr", "bin", "zsh")

      Fluxion::Executor::DefaultShellProbe.new
        .probe(shell_item(wanted), passwd_runner(File.join(directory, "bin", "zsh")))
        .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  it "does not take a shell for the one it is a symlink to" do
    # sh is a link to bash on Arch, and behaves differently under that name.
    directory = File.tempname("fluxion-shell-spec")
    Dir.mkdir_p(directory)
    begin
      File.write(File.join(directory, "bash"), "")
      File.symlink(File.join(directory, "bash"), File.join(directory, "sh"))

      Fluxion::Executor::DefaultShellProbe.new
        .probe(shell_item(File.join(directory, "sh")), passwd_runner(File.join(directory, "bash")))
        .should be_a(Fluxion::InstallationStatus::NotInstalled)
    ensure
      FileUtils.rm_rf(directory)
    end
  end
end

describe Fluxion::Executor::DefaultShellExecutor do
  it "refuses a shell that /etc/shells does not list" do
    # Run by root, chsh only warns and changes it anyway.
    shells = File.tempname("fluxion-shells")
    File.write(shells, "# login shells\n/bin/bash\n")
    begin
      executor = Fluxion::Executor::DefaultShellExecutor.new(shells)
      step = Fluxion::DefaultShellStep.new("login-shell", "/bin/sh")
      runner = Fluxion::Executor::FakeShellRunner.new

      result = executor.execute(step, executor.items(step).first, runner) { }

      result.as(Fluxion::StepResult::Failure).error_message.should contain("/bin/sh is not listed in #{shells}")
      runner.commands.should be_empty
    ensure
      File.delete(shells)
    end
  end

  it "changes the shell of the account by name, through sudo" do
    # Not `chsh` as the user: that asks for a password on the terminal.
    shells = File.tempname("fluxion-shells")
    File.write(shells, "/bin/sh\n")
    begin
      executor = Fluxion::Executor::DefaultShellExecutor.new(shells)
      step = Fluxion::DefaultShellStep.new("login-shell", "/bin/sh")
      runner = Fluxion::Executor::FakeShellRunner.new

      executor.execute(step, executor.items(step).first, runner) { }.should be_a(Fluxion::StepResult::Success)

      runner.argv.should eq([["sudo", "chsh", "-s", "/bin/sh", Fluxion::Host.target_user]])
    ensure
      File.delete(shells)
    end
  end
end

describe Fluxion::Executor::UserGroupProbe do
  it "asks about the account it runs as when the step names no user" do
    step = Fluxion::UserGroupsStep.new("groups", ["docker"])
    item = Fluxion::StepItem.new(step.name, "docker", Fluxion::ItemType::UserGroup, step: step)
    runner = Fluxion::Executor::FakeShellRunner.new.on("id -nG", 0, "me wheel docker\n")

    Fluxion::Executor::UserGroupProbe.new.probe(item, runner)
      .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    runner.argv.first.should eq(["id", "-nG", Fluxion::Host.target_user])
  end
end
