require "../spec_helper"

private alias Level = Fluxion::CLI::DoctorCheck::Level

# Lays out the parts of a root filesystem pacman's readiness is read from.
private def with_root(& : String -> T) : T forall T
  CliHelpers.in_directory do |root|
    %w[var/lib/pacman/sync var/lib/pacman/local etc/pacman.d/gnupg proc].each do |directory|
      Dir.mkdir_p(File.join(root, directory))
    end
    File.write(File.join(root, "etc/pacman.d/gnupg/pubring.gpg"), "")
    yield root
  end
end

private def touch(path : String, at : Time) : Nil
  Dir.mkdir_p(File.dirname(path))
  File.write(path, "")
  File.utime(at, at, path)
end

private NOW = Time.utc(2026, 12, 25)

describe Fluxion::CLI::PacmanReadiness do
  describe "the database lock" do
    it "passes when there is none" do
      with_root do |root|
        Fluxion::CLI::PacmanReadiness.new(root, NOW).lock.level.should eq(Level::Pass)
      end
    end

    it "fails on a lock nobody holds, with the command that removes it" do
      # What an interrupted pacman leaves behind. Every package step then
      # fails with "unable to lock database" after waiting out the budget.
      with_root do |root|
        lock = File.join(root, "var/lib/pacman/db.lck")
        File.write(lock, "")
        check = Fluxion::CLI::PacmanReadiness.new(root, NOW).lock

        check.level.should eq(Level::Fail)
        check.detail.should contain("no package manager is running")
        check.hint.to_s.should contain("sudo rm #{lock}")
      end
    end

    it "only warns while a package manager is running" do
      with_root do |root|
        File.write(File.join(root, "var/lib/pacman/db.lck"), "")
        Dir.mkdir_p(File.join(root, "proc/4242"))
        File.write(File.join(root, "proc/4242/comm"), "pacman\n")
        check = Fluxion::CLI::PacmanReadiness.new(root, NOW).lock

        check.level.should eq(Level::Warn)
        check.detail.should eq("held by pacman (pid 4242)")
      end
    end
  end

  describe "the keyring" do
    it "fails when it was never initialised" do
      with_root do |root|
        File.delete(File.join(root, "etc/pacman.d/gnupg/pubring.gpg"))
        check = Fluxion::CLI::PacmanReadiness.new(root, NOW).keyring.not_nil!
        check.level.should eq(Level::Fail)
        check.hint.to_s.should contain("pacman-key --init")
      end
    end

    it "warns about a keyring package installed long ago, by name and age" do
      with_root do |root|
        touch(File.join(root, "var/lib/pacman/local/archlinux-keyring-20260101-1/desc"), NOW - 200.days)
        touch(File.join(root, "var/lib/pacman/local/cachyos-keyring-20261201-1/desc"), NOW - 10.days)
        check = Fluxion::CLI::PacmanReadiness.new(root, NOW).keyring_age.not_nil!

        check.level.should eq(Level::Warn)
        check.detail.should contain("archlinux-keyring (200 days)")
        check.detail.should_not contain("cachyos-keyring")
      end
    end

    it "passes when every keyring package is recent" do
      with_root do |root|
        touch(File.join(root, "var/lib/pacman/local/archlinux-keyring-20261201-1/desc"), NOW - 10.days)
        Fluxion::CLI::PacmanReadiness.new(root, NOW).keyring_age.not_nil!.level.should eq(Level::Pass)
      end
    end
  end

  describe "the sync databases" do
    it "warns when they are older than the mirrors keep packages for" do
      with_root do |root|
        touch(File.join(root, "var/lib/pacman/sync/core.db"), NOW - 30.days)
        touch(File.join(root, "var/lib/pacman/sync/extra.db"), NOW - 1.day)
        check = Fluxion::CLI::PacmanReadiness.new(root, NOW).databases

        check.level.should eq(Level::Warn)
        check.detail.should eq("last refreshed 30 days ago")
        check.hint.to_s.should contain("sudo pacman -Syu")
        # Never a bare -Sy: that is the partial upgrade pacman warns against.
        check.hint.to_s.should_not match(/-Sy\b/)
      end
    end

    it "passes on fresh ones and warns when there are none" do
      with_root do |root|
        Fluxion::CLI::PacmanReadiness.new(root, NOW).databases.level.should eq(Level::Warn)
        touch(File.join(root, "var/lib/pacman/sync/core.db"), NOW - 2.hours)
        Fluxion::CLI::PacmanReadiness.new(root, NOW).databases.level.should eq(Level::Pass)
      end
    end
  end
end

describe Fluxion::CLI::HostReadiness do
  df = "Filesystem 1024-blocks Used Available Capacity Mounted on\n" \
       "/dev/a 100000000 1 52428800 1% /\n" \
       "/dev/b 100000000 1 3145728 97% /home\n"

  it "reports free space per filesystem, warning when a profile may not fit" do
    runner = Fluxion::Executor::FakeShellRunner.new.on("df -Pk", 0, df)
    checks = Fluxion::CLI::HostReadiness.new(runner).disk(["/", "/home/me"])

    checks.map(&.name).should eq(["disk space /", "disk space /home"])
    checks.map(&.level).should eq([Level::Pass, Level::Warn])
    checks.first.detail.should eq("50.0 GiB free")
  end

  it "fails when there is no room for a transaction at all" do
    runner = Fluxion::Executor::FakeShellRunner.new
      .on("df -Pk", 0, "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/a 1 1 204800 99% /\n")
    Fluxion::CLI::HostReadiness.new(runner).disk(["/"]).first.level.should eq(Level::Fail)
  end

  it "asks the first mirror pacman would use, and only warns when it is unreachable" do
    CliHelpers.in_directory do |directory|
      mirrorlist = File.join(directory, "mirrorlist")
      File.write(mirrorlist, "# Server = https://commented.example/$repo\nServer = https://mirror.example/$repo/os/$arch\n")
      asked = [] of String
      readiness = Fluxion::CLI::HostReadiness.new(Fluxion::Executor::FakeShellRunner.new,
        ->(host : String) { asked << host; false })
      check = readiness.network(mirrorlist)

      asked.should eq(["mirror.example"])
      check.level.should eq(Level::Warn)
      check.detail.should contain("mirror.example")
    end
  end
end

describe "fluxion doctor" do
  flatpak_later = ProfileHelpers.manifest_phases(<<-YAML, distribution: "arch")
    - name: base
      steps:
        - name: system
          kind: pacman-packages
          spec:
            packages: [flatpak]
    - name: apps
      dependsOn: [base]
      steps:
        - name: desktop
          kind: flatpak-packages
          spec:
            apps: [org.mozilla.firefox]
        - name: aur
          kind: aur-packages
          spec:
            packageManager: paru
            packages: [visual-studio-code-bin]
    YAML

  it "does not fail a fresh machine for lacking what the profile is about to install" do
    ProfileHelpers.with_profile(flatpak_later) do |path|
      with_root do |root|
        runner = Fluxion::Executor::FakeShellRunner.new.on("df -Pk", 0, "h\n/dev/a 1 1 52428800 1% /\n")
        result = CliHelpers.run(["doctor", "-c", path], CliHelpers.offline_deps(runner, system_root: root))

        result.stdout.should match(/\[warn\] flatpak command +not installed yet; step 'system' installs it/)
        # Nothing in the profile installs paru, so that one is still a failure.
        result.stdout.should match(/\[fail\] paru command +not found on PATH/)
        result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
      end
    end
  end

  it "includes pacman's readiness on an Arch host, and prints each hint" do
    ProfileHelpers.with_profile(flatpak_later) do |path|
      with_root do |root|
        File.write(File.join(root, "var/lib/pacman/db.lck"), "")
        result = CliHelpers.run(["doctor", "-c", path], CliHelpers.offline_deps(system_root: root))

        result.stdout.should match(/\[fail\] pacman lock/)
        result.stdout.should contain("sudo rm #{File.join(root, "var/lib/pacman/db.lck")}")
        result.stdout.should match(/\[pass\] pacman keyring/)
        result.stdout.should match(/\[pass\] network/)
      end
    end
  end

  it "leaves pacman out on a host that has none" do
    ProfileHelpers.with_profile(flatpak_later) do |path|
      deps = CliHelpers.offline_deps(host: ProfileHelpers.fedora_host)
      CliHelpers.run(["doctor", "-c", path], deps).stdout.should_not contain("pacman lock")
    end
  end

  it "answers in JSON, with the failing checks deciding the exit code" do
    ProfileHelpers.with_profile(flatpak_later) do |path|
      with_root do |root|
        result = CliHelpers.run(["doctor", "-c", path, "--format", "json"],
          CliHelpers.offline_deps(system_root: root, reachable: false))

        result.json["ok"].as_bool.should be_false
        network = result.json["checks"].as_a.find!(&.["name"].== "network")
        network["level"].should eq("warn")
        network["hint"].as_s.should contain("network is up")
        result.exit_code.should eq(Fluxion::CLI::ExitCode::ExternalDependencyError)
      end
    end
  end
end
