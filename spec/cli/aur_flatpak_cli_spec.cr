require "../spec_helper"

# The CLI's share of the AUR and Flatpak work: what `import flatpaks` writes
# and what `doctor` says about a command the profile itself installs.

private def cli(arguments : Array(String), deps : Fluxion::CLI::Deps = Fluxion::CLI::Deps.new) : {Fluxion::CLI::ExitCode, String}
  output = IO::Memory.new
  code = Fluxion::CLI::Style.with_color(false) do
    Fluxion::CLI::App.new(Fluxion::CLI::GlobalOptions.new, output, IO::Memory.new, deps).run(arguments)
  end
  {code, output.to_s}
end

private def import_flatpaks(runner : Fluxion::Executor::FakeShellRunner) : String
  directory = File.tempname("fluxion-import")
  Dir.mkdir_p(directory)
  path = File.join(directory, "flatpaks.yaml")
  # An Arch host whatever machine the suite runs on: import refuses to write
  # a profile for a distribution it cannot recognise.
  cli(["import", "flatpaks", "--from-host", "--output", path], CliHelpers.offline_deps(runner))
  File.read(path)
ensure
  FileUtils.rm_rf(directory) if directory
end

describe "import flatpaks" do
  it "writes one step per installation, each with its scope and its own remote" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
      .on("list --system", 0, "org.mozilla.firefox\tflathub\n")
      .on("list --user", 0, "com.github.tchx84.Flatseal\tflathub-beta\n")

    profile = import_flatpaks(runner)

    profile.should contain(<<-STEP)
              - name: flatpaks-flathub-system
                kind: flatpak-packages
                spec:
                  remote: flathub
                  scope: system
                  apps:
                    - org.mozilla.firefox
      STEP
    profile.should contain(<<-STEP)
              - name: flatpaks-flathub-beta-user
                kind: flatpak-packages
                spec:
                  remote: flathub-beta
                  scope: user
                  apps:
                    - com.github.tchx84.Flatseal
      STEP
  end

  it "names the step for its remote alone when only one installation has applications" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
      .on("list --user", 0, "com.github.tchx84.Flatseal\tflathub\n")

    profile = import_flatpaks(runner)

    profile.should contain("- name: flatpaks-flathub\n")
    profile.should contain("scope: user")
    profile.should_not contain("scope: system")
  end

  it "writes a profile that validates" do
    runner = Fluxion::Executor::FakeShellRunner.new.available("flatpak")
      .on("list --system", 0, "org.mozilla.firefox\tflathub\n")
      .on("list --user", 0, "com.github.tchx84.Flatseal\tflathub\n")

    result = ProfileHelpers.parse(import_flatpaks(runner))

    result.errors.should be_empty
    result.step("flatpaks-flathub-user").as(Fluxion::FlatpakStep).scope.should eq(Fluxion::FlatpakScope::User)
  end
end

describe "doctor" do
  it "does not fail on a command an earlier step of the profile installs" do
    yaml = ProfileHelpers.manifest(<<-STEPS, distribution: "arch")
      - name: base
        kind: pacman-packages
        spec:
          packages: [fluxion-spec-flatpak-stand-in]
      - name: helper
        kind: aur-helper
        spec:
          helper: yay
      - name: aur
        kind: aur-packages
        spec:
          packageManager: yay
          packages: [some-bin]
      STEPS

    ProfileHelpers.with_profile(yaml) do |path|
      _, report = cli(["doctor", "-c", path])

      # yay is not on the machine that runs the specs, and the helper step
      # brings it.
      report.should contain("[warn] yay command")
      report.should contain("not installed yet; step 'helper' installs it")
      report.should_not contain("[fail] yay command")
    end
  end

  it "still fails on a helper nothing in the profile provides" do
    yaml = ProfileHelpers.manifest(<<-STEPS, distribution: "arch")
      - name: aur
        kind: aur-packages
        spec:
          packageManager: yay
          packages: [some-bin]
      STEPS

    ProfileHelpers.with_profile(yaml) do |path|
      _, report = cli(["doctor", "-c", path])
      report.should contain("[fail] yay command")
    end
  end
end
