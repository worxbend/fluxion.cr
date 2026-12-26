require "../spec_helper"

# This is the one repository executor that edits a file it does not own —
# /etc/pacman.conf, which the distribution and the user also write to, and
# which every pacman command reads. What it must never do is leave that file
# in a state pacman cannot use.

private FINGERPRINT = "E358702F10F89BE4DA842E54E180D096BE26A4F4"

private def with_config(body : String?, & : String ->) : Nil
  directory = File.tempname("fluxion-pacman-spec")
  Dir.mkdir_p(directory)
  path = File.join(directory, "pacman.conf")
  File.write(path, body) if body
  begin
    yield path
  ensure
    FileUtils.rm_rf(directory) rescue nil
  end
end

private def repository(config : String, enabled : Bool = true,
                       server : String? = "https://cdn.example/$repo/$arch",
                       include_path : String? = nil,
                       key : Fluxion::PacmanSigningKey? = nil) : Fluxion::PacmanRepositoryStep
  Fluxion::PacmanRepositoryStep.new(
    name: "chaotic-aur", repository: "chaotic-aur", config: config, server: server,
    sig_level: "Required DatabaseOptional", include_path: include_path,
    enabled: enabled, signing_key: key)
end

# Stands in for the privileged file commands and for `pacman-conf`, acting on
# the scratch files, so a spec can read the file the executor would have left
# behind. Everything else is answered like the plain fake.
private class ConfigRunner < Fluxion::Executor::FakeShellRunner
  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    result = super(command, &sink)
    argv = command.argv
    return result unless result.success?

    case {argv[0]?, argv[1]?}
    when {"sudo", "install"}, {"sudo", "cp"} then File.copy(argv[-2], argv[-1])
    when {"sudo", "mv"}                      then File.rename(argv[-2], argv[-1])
    when {"sudo", "rm"}                      then File.delete?(argv[-1])
    when {"pacman-conf", "--config"}         then return pacman_conf(argv)
    end
    result
  end

  # `--repo-list` prints the section names; `--repo NAME` prints its servers.
  private def pacman_conf(argv : Array(String)) : Fluxion::ProcessResult
    text = File.read(argv[2])
    if argv[3] == "--repo-list"
      names = text.lines.compact_map { |line| line.strip.match(/\A\[(.+)\]\z/).try(&.[1]) }
      return Fluxion::ProcessResult.new(0, names.reject("options").join('\n'))
    end

    servers = Fluxion::Executor::PacmanConf.new(text).directives(argv[4]) || [] of Fluxion::Executor::PacmanConf::Directive
    # An Include stands for a mirrorlist; "empty-mirrorlist" is one with
    # every server commented out.
    lines = servers.compact_map do |entry|
      next "Server = #{entry.value}" if entry.key == "Server"
      "Server = https://from.mirrorlist/" if entry.key == "Include" && !entry.value.includes?("empty")
    end
    Fluxion::ProcessResult.new(0, lines.join('\n'))
  end
end

private def execute(step : Fluxion::PacmanRepositoryStep,
                    runner : Fluxion::Executor::FakeShellRunner) : Fluxion::StepResult
  executor = Fluxion::Executor::PacmanRepositoryExecutor.new
  executor.execute(step, executor.items(step).first, runner) { }
end

private SECTION = "[chaotic-aur]\nSigLevel = Required DatabaseOptional\nServer = https://cdn.example/$repo/$arch\n"

describe Fluxion::Executor::PacmanRepositoryExecutor do
  it "adds the section, keeps the old file, and refreshes and upgrades together" do
    with_config("[options]\nHoldPkg = pacman\n") do |config|
      runner = ConfigRunner.new
      execute(repository(config), runner).should be_a(Fluxion::StepResult::Success)

      File.read(config).should eq("[options]\nHoldPkg = pacman\n\n#{SECTION}")
      File.read(config + ".fluxion-backup").should eq("[options]\nHoldPkg = pacman\n")
      runner.argv.should contain(["sudo", "pacman", "-Syu", "--noconfirm"])
      # A refresh with no upgrade is how a partial upgrade starts.
      runner.argv.any?(&.includes?("-Sy")).should be_false
    end
  end

  it "has pacman parse the staged file before it replaces the live one" do
    with_config("[options]\n") do |config|
      runner = ConfigRunner.new
      execute(repository(config), runner)

      joined = runner.argv.map(&.join(' '))
      staged = joined.index! { |line| line.includes?("install -m 0644") && line.ends_with?("pacman.conf.fluxion-new") }
      parsed = joined.index!(&.starts_with?("pacman-conf --config #{config}.fluxion-new --repo-list"))
      replaced = joined.index!(&.starts_with?("sudo mv -f -T -- #{config}.fluxion-new #{config}"))
      (staged < parsed < replaced).should be_true
    end
  end

  it "does nothing at all when the section already says what the profile says" do
    # Hand-written, with its own spacing and a trailing space on the header.
    original = "[options]\n\n[chaotic-aur] \nSigLevel=Required   DatabaseOptional\nServer = https://cdn.example/$repo/$arch\n"
    with_config(original) do |config|
      runner = ConfigRunner.new
      execute(repository(config), runner).should be_a(Fluxion::StepResult::Success)

      File.read(config).should eq(original)
      runner.commands.should be_empty
    end
  end

  # A run stopped between writing the section and the end of the sync: the
  # text says done, and pacman can install nothing from the repository.
  it "synchronises a repository that is configured but has no database, without rewriting the file" do
    with_config(nil) do |config|
      databases = File.join(File.dirname(config), "db")
      Dir.mkdir_p(File.join(databases, "sync"))
      original = "[options]\nDBPath = #{databases}\n\n#{SECTION}"
      File.write(config, original)
      runner = ConfigRunner.new

      execute(repository(config), runner).should be_a(Fluxion::StepResult::Success)

      File.read(config).should eq(original)
      runner.argv.reject { |argv| argv[1]? == "-Qqn" }.should eq([["sudo", "pacman", "-Syu", "--noconfirm"]])

      # With the database there, nothing is left to do.
      File.touch(File.join(databases, "sync", "chaotic-aur.db"))
      again = ConfigRunner.new
      execute(repository(config), again).should be_a(Fluxion::StepResult::Success)
      again.commands.should be_empty
    end
  end

  it "says so, and takes nothing back, when that synchronisation fails" do
    with_config(nil) do |config|
      databases = File.join(File.dirname(config), "db")
      Dir.mkdir_p(File.join(databases, "sync"))
      original = "[options]\nDBPath = #{databases}\n\n#{SECTION}"
      File.write(config, original)
      runner = ConfigRunner.new.on("pacman -Syu", 1, "error: failed to synchronize all databases (unable to connect)\n")

      result = execute(repository(config), runner)

      result.as(Fluxion::StepResult::Failure).error_message.should contain("already configures")
      File.read(config).should eq(original)
    end
  end

  it "rewrites a section whose server has changed, in place" do
    with_config("[options]\n\n[chaotic-aur] \nServer = https://old.example/$repo\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n") do |config|
      execute(repository(config), ConfigRunner.new).should be_a(Fluxion::StepResult::Success)

      File.read(config).should eq("[options]\n\n#{SECTION}\n[core]\nInclude = /etc/pacman.d/mirrorlist\n")
    end
  end

  it "writes nothing for a disabled repository that is not configured" do
    # It used to write a live `[name]` header over a commented-out body: a
    # repository with no servers, which fails every sync of every repository.
    with_config("[options]\n") do |config|
      runner = ConfigRunner.new
      execute(repository(config, enabled: false), runner).should be_a(Fluxion::StepResult::Success)

      File.read(config).should eq("[options]\n")
      runner.commands.should be_empty
    end
  end

  it "removes a configured repository the profile disables, without a sync" do
    with_config("[options]\n\n#{SECTION}\n[core]\nInclude = /etc/pacman.d/mirrorlist\n") do |config|
      runner = ConfigRunner.new
      execute(repository(config, enabled: false), runner).should be_a(Fluxion::StepResult::Success)

      File.read(config).should eq("[options]\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n")
      runner.ran?("pacman -Syu").should be_false
    end
  end

  it "leaves the live file untouched when pacman cannot read the staged one" do
    with_config("[options]\n") do |config|
      runner = ConfigRunner.new
      runner.on("pacman-conf --config", 1, "error parsing '#{config}.fluxion-new'")

      result = execute(repository(config), runner).should be_a(Fluxion::StepResult::Failure)

      result.error_message.should contain("left untouched")
      File.read(config).should eq("[options]\n")
      File.exists?(config + ".fluxion-new").should be_false
      runner.ran?("pacman -Syu").should be_false
    end
  end

  it "refuses a repository whose mirrorlist offers no server" do
    with_config("[options]\n") do |config|
      step = repository(config, server: nil, include_path: "/etc/pacman.d/empty-mirrorlist")

      result = execute(step, ConfigRunner.new).should be_a(Fluxion::StepResult::Failure)

      result.error_message.should contain("would have no servers")
      File.read(config).should eq("[options]\n")
    end
  end

  it "puts the old file back when pacman cannot synchronise with the new repository" do
    with_config("[options]\n") do |config|
      runner = ConfigRunner.new
      runner.on("pacman -Syu", 1, "error: failed to synchronize all databases (unable to connect)")

      result = execute(repository(config), runner).should be_a(Fluxion::StepResult::Failure)

      result.error_message.should contain("was put back as it was")
      File.read(config).should eq("[options]\n")
    end
  end

  it "keeps the repository when only the upgrade after the sync failed" do
    with_config("[options]\n") do |config|
      runner = ConfigRunner.new
      runner.on("pacman -Syu", 1, "error: failed to prepare transaction (conflicting dependencies)")

      result = execute(repository(config), runner).should be_a(Fluxion::StepResult::Failure)

      result.error_message.should contain("is configured, but the upgrade after it failed")
      File.read(config).should contain("[chaotic-aur]")
    end
  end

  it "remembers that upgrade as failed, for the package steps after it" do
    with_config("[options]\n") do |config|
      upgrades = Fluxion::Executor::PacmanUpgrades.new
      runner = ConfigRunner.new
      runner.on("pacman -Syu", 1, "error: failed to prepare transaction (conflicting dependencies)")
      runner.on("pacman -Qu", 0, "glibc 2.40-1 -> 2.41-1\n")
      step = repository(config)
      executor = Fluxion::Executor::PacmanRepositoryExecutor.new(upgrades)

      executor.execute(step, executor.items(step).first, runner) { }

      upgrades.standing?.should be_true
    end
  end

  it "refuses to rewrite a config that is not a regular file" do
    with_config(nil) do |config|
      Dir.mkdir(config)
      execute(repository(config), ConfigRunner.new).should be_a(Fluxion::StepResult::Failure)
    end
  end

  describe "signing key" do
    key = Fluxion::PacmanSigningKey.new(Fluxion::Fingerprint.new(FINGERPRINT), keyserver: "keyserver.ubuntu.com")

    it "receives and locally signs the declared fingerprint before the section is written" do
      with_config("[options]\n") do |config|
        runner = ConfigRunner.new
        runner.on("--list-keys", 2)
        execute(repository(config, key: key), runner).should be_a(Fluxion::StepResult::Success)

        joined = runner.argv.map(&.join(' '))
        received = joined.index!("sudo pacman-key --keyserver keyserver.ubuntu.com --recv-keys #{FINGERPRINT}")
        signed = joined.index!("sudo pacman-key --lsign-key #{FINGERPRINT}")
        staged = joined.index!(&.includes?("install -m 0644"))
        (received < signed < staged).should be_true
      end
    end

    it "leaves a key pacman already trusts alone" do
      with_config("[options]\n") do |config|
        runner = ConfigRunner.new
        runner.on("--list-keys", 0, "pub:f:255:22:E180D096BE26A4F4:1798200590:::-:::scSC::::::23::0:\nfpr:::::::::#{FINGERPRINT}:\n")
        execute(repository(config, key: key), runner).should be_a(Fluxion::StepResult::Success)

        runner.ran?("pacman-key").should be_false
      end
    end

    it "signs a key that is in the keyring but not trusted" do
      with_config("[options]\n") do |config|
        runner = ConfigRunner.new
        runner.on("--list-keys", 0, "pub:-:255:22:E180D096BE26A4F4:1798200590:::-:::scSC::::::23::0:\n")
        execute(repository(config, key: key), runner)

        runner.ran?("pacman-key --lsign-key #{FINGERPRINT}").should be_true
      end
    end

    it "does not write the section when the key could not be trusted" do
      with_config("[options]\n") do |config|
        runner = ConfigRunner.new
        runner.on("--list-keys", 2).on("--recv-keys", 2, "gpg: keyserver receive failed: No data")

        result = execute(repository(config, key: key), runner).should be_a(Fluxion::StepResult::Failure)

        result.error_message.should contain("receive key #{FINGERPRINT}")
        File.read(config).should eq("[options]\n")
      end
    end

    it "does not touch pacman's keyring for a disabled repository" do
      with_config("[options]\n") do |config|
        runner = ConfigRunner.new
        execute(repository(config, enabled: false, key: key), runner)

        runner.commands.should be_empty
      end
    end
  end

  it "previews the upgrade it will run, and a removal as a removal" do
    executor = Fluxion::Executor::PacmanRepositoryExecutor.new
    step = repository("/etc/pacman.conf")
    executor.commands(step, executor.items(step).first).first.argv.join(' ')
      .should eq("write [chaotic-aur] to /etc/pacman.conf then sudo pacman -Syu --noconfirm")

    disabled = repository("/etc/pacman.conf", enabled: false)
    executor.commands(disabled, executor.items(disabled).first).first.argv.join(' ')
      .should eq("remove [chaotic-aur] from /etc/pacman.conf")
  end
end

describe "pacman-repository probe" do
  probe = Fluxion::Executor::RepositoryFileProbe.new

  it "reports a section that says what the profile says as installed" do
    with_config("[options]\n\n[chaotic-aur] \nSigLevel = Required DatabaseOptional\nServer = https://cdn.example/$repo/$arch\n") do |config|
      step = repository(config)
      item = Fluxion::Executor::PacmanRepositoryExecutor.new.items(step).first

      probe.probe(item, Fluxion::Executor::FakeShellRunner.new).should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    end
  end

  it "reports a configured repository pacman has no database for as not done yet" do
    with_config(nil) do |config|
      databases = File.join(File.dirname(config), "db")
      Dir.mkdir_p(File.join(databases, "sync"))
      File.write(config, "[options]\nDBPath = #{databases}\n\n#{SECTION}")
      step = repository(config)
      item = Fluxion::Executor::PacmanRepositoryExecutor.new.items(step).first

      probe.probe(item, Fluxion::Executor::FakeShellRunner.new).to_s.should contain("no database for it yet")

      File.touch(File.join(databases, "sync", "chaotic-aur.db"))
      probe.probe(item, Fluxion::Executor::FakeShellRunner.new).should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    end
  end

  it "reports a section with another server as absent" do
    # Presence of the header used to be enough, so a changed server was never
    # applied.
    with_config("[options]\n\n[chaotic-aur]\nSigLevel = Required DatabaseOptional\nServer = https://old.example/\n") do |config|
      step = repository(config)
      item = Fluxion::Executor::PacmanRepositoryExecutor.new.items(step).first

      probe.probe(item, Fluxion::Executor::FakeShellRunner.new).should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end

  it "reports a disabled repository as satisfied while it is not configured, and absent while it is" do
    with_config("[options]\n") do |config|
      step = repository(config, enabled: false)
      item = Fluxion::Executor::PacmanRepositoryExecutor.new.items(step).first
      runner = Fluxion::Executor::FakeShellRunner.new

      probe.probe(item, runner).should be_a(Fluxion::InstallationStatus::InstalledByProbe)

      File.write(config, "[options]\n\n#{SECTION}")
      probe.probe(item, runner).should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end

  it "reports a configured repository whose key pacman does not trust as absent" do
    with_config("[options]\n\n#{SECTION}") do |config|
      key = Fluxion::PacmanSigningKey.new(Fluxion::Fingerprint.new(FINGERPRINT))
      step = repository(config, key: key)
      item = Fluxion::Executor::PacmanRepositoryExecutor.new.items(step).first

      untrusted = Fluxion::Executor::FakeShellRunner.new.on("--list-keys", 2)
      probe.probe(item, untrusted).should be_a(Fluxion::InstallationStatus::NotInstalled)

      trusted = Fluxion::Executor::FakeShellRunner.new.on("--list-keys", 0, "pub:f:255:22:E180D096BE26A4F4:::::::\n")
      probe.probe(item, trusted).should be_a(Fluxion::InstallationStatus::InstalledByProbe)
    end
  end
end

describe Fluxion::PacmanRepositoryStep do
  it "fingerprints the settings its item key does not carry" do
    first = repository("/etc/pacman.conf")
    moved = repository("/etc/pacman.conf", server: "https://elsewhere.example/$repo")
    disabled = repository("/etc/pacman.conf", enabled: false)

    first.content_digest.should eq(repository("/etc/pacman.conf").content_digest)
    first.content_digest.should_not eq(moved.content_digest)
    first.content_digest.should_not eq(disabled.content_digest)
  end
end

describe "what the pacman repository executor says while it works" do
  it "is shown without --show-output: it replaces pacman.conf and upgrades the system" do
    with_config("[options]\n") do |config|
      said = [] of String
      executor = Fluxion::Executor::PacmanRepositoryExecutor.new
      step = repository(config)
      executor.execute(step, executor.items(step).first, ConfigRunner.new) { |line| said << line }

      shown = said.select(&.matches?(Fluxion::CLI::Reporter::NOTICE))
      shown.size.should eq(2)
      shown.first.should eq("writing #{config}; the previous version is kept as #{config}.fluxion-backup")
      shown.last.should contain("pacman -Syu")
    end
  end
end
