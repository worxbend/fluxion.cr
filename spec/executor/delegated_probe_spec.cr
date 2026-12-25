require "../spec_helper"

# The delegated kinds had no probe at all, so `status` called every one of
# them "unknown" and a second apply downloaded every binary and font again.
# The probes read each tool's own plan; these pin what they make of the text
# the pinned releases actually print, captured from the real tools.

private def with_directory(& : String ->) : Nil
  directory = File.tempname("fluxion-delegated-probe-spec")
  Dir.mkdir_p(directory)
  begin
    yield directory
  ensure
    FileUtils.rm_rf(directory) rescue nil
  end
end

private def touch(path : String, mode : Int32 = 0o644) : Nil
  Dir.mkdir_p(File.dirname(path))
  File.write(path, "")
  File.chmod(path, mode)
end

# A runner on which the tool is "on PATH", so the broker resolves it without a
# download, and which answers any invocation of it with `plan`.
private def runner_answering(tool : String, plan : String, exit_code : Int32 = 0) : Fluxion::Executor::FakeShellRunner
  Fluxion::Executor::FakeShellRunner.new.available(tool).on(tool, exit_code, plan)
end

private def item_of(step : Fluxion::Step, executor : Fluxion::Executor::StepExecutor, index : Int32 = 0) : Fluxion::StepItem
  executor.items(step)[index]
end

private def binstaller_plan(apps : String, system : String) : String
  <<-PLAN
    binstaller plan
    tools: 2
    apps dir: #{apps} (not created)
    sudo risk: YES - 1 sudo symlink command(s) require elevated privileges
    1. kind
       destination: #{apps}/kind/bin
       version: concrete v0.31.0
       download: https://kind.sigs.k8s.io/dl/v0.31.0/kind-linux-amd64
       executables:
         #{apps}/kind/bin/kind mode 0755
       symlinks: none
    2. neovim
       destination: #{apps}/neovim
       version: dynamic latest-url
       executables:
         #{apps}/neovim/bin/nvim mode 0755
       symlinks:
         [local] ln -sfn '#{apps}/neovim/bin/nvim' '#{apps}/neovim/bin/vim'
         [sudo risk] sudo ln -sfn '#{apps}/neovim/bin/nvim' '#{system}/nvim'
    PLAN
end

private def install_binstaller_tools(apps : String, system : String) : Nil
  touch(File.join(apps, "kind/bin/kind"), 0o755)
  touch(File.join(apps, "neovim/bin/nvim"), 0o755)
  File.symlink(File.join(apps, "neovim/bin/nvim"), File.join(apps, "neovim/bin/vim"))
  Dir.mkdir_p(system)
  File.symlink(File.join(apps, "neovim/bin/nvim"), File.join(system, "nvim"))
end

private def binstaller_status(config : String, plan : String, **step_options) : {Fluxion::InstallationStatus, Fluxion::Executor::FakeShellRunner}
  step = Fluxion::BinstallerProfileStep.new("binaries", config, **step_options)
  runner = runner_answering("binstaller", plan)
  status = Fluxion::Executor::BinstallerProbe.new.probe(item_of(step, Fluxion::Executor::BinstallerExecutor.new), runner)
  {status, runner}
end

describe Fluxion::Executor::BinstallerProbe do
  it "is installed when every planned executable and symlink is in place" do
    with_directory do |root|
      config = File.join(root, "binstaller.yaml")
      File.write(config, "kind: BinaryDistributionProfile\n")
      install_binstaller_tools(File.join(root, "apps"), File.join(root, "system"))

      status, runner = binstaller_status(config, binstaller_plan(File.join(root, "apps"), File.join(root, "system")))

      status.should be_a(Fluxion::InstallationStatus::InstalledByProbe)
      # Asked through `plan`, the one verb that cannot install anything.
      runner.argv.should eq([["/usr/bin/binstaller", "plan", "--config", config]])
    end
  end

  it "is not installed when one executable is gone" do
    with_directory do |root|
      config = File.join(root, "binstaller.yaml")
      File.write(config, "")
      apps = File.join(root, "apps")
      install_binstaller_tools(apps, File.join(root, "system"))
      File.delete(File.join(apps, "kind/bin/kind"))

      status, _ = binstaller_status(config, binstaller_plan(apps, File.join(root, "system")))
      status.should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end

  it "is not installed when a sudo symlink points somewhere else" do
    # /usr/local/bin/nvim pointing at a distribution's own nvim is the usual
    # way this happens; the tool is "there" and the profile is not applied.
    with_directory do |root|
      config = File.join(root, "binstaller.yaml")
      File.write(config, "")
      apps, system = File.join(root, "apps"), File.join(root, "system")
      install_binstaller_tools(apps, system)
      File.delete(File.join(system, "nvim"))
      File.symlink("/usr/bin/true", File.join(system, "nvim"))

      status, _ = binstaller_status(config, binstaller_plan(apps, system))
      status.should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end

  it "asks about exactly the tools the step selects" do
    with_directory do |root|
      config = File.join(root, "binstaller.yaml")
      File.write(config, "")

      _, runner = binstaller_status(config, "", only: ["kind"], skip: ["zig"])

      runner.argv.first.should eq(
        ["/usr/bin/binstaller", "plan", "--config", config, "--only", "kind", "--skip", "zig"])
    end
  end

  it "is unknown rather than missing when the plan cannot be read" do
    # A release that words its plan differently must not make every profile
    # look uninstalled — or, worse, installed.
    with_directory do |root|
      config = File.join(root, "binstaller.yaml")
      File.write(config, "")

      status, _ = binstaller_status(config, "plan: 2 tools, see --json\n")

      status.should be_a(Fluxion::InstallationStatus::Unknown)
      status.as(Fluxion::InstallationStatus::Unknown).reason.should contain("could not read")
    end
  end

  it "is unknown, with binstaller's own reason, when binstaller refuses the config" do
    with_directory do |root|
      config = File.join(root, "binstaller.yaml")
      File.write(config, "")
      step = Fluxion::BinstallerProfileStep.new("binaries", config, only: ["nope"])
      runner = runner_answering("binstaller", "selection: unknown tool 'nope'\n", exit_code: 1)

      status = Fluxion::Executor::BinstallerProbe.new.probe(
        item_of(step, Fluxion::Executor::BinstallerExecutor.new), runner)

      status.as(Fluxion::InstallationStatus::Unknown).reason.should contain("unknown tool 'nope'")
    end
  end

  it "is unknown when the config is not there, without running anything" do
    step = Fluxion::BinstallerProfileStep.new("binaries", "/nope/binstaller.yaml")
    runner = runner_answering("binstaller", "")

    status = Fluxion::Executor::BinstallerProbe.new.probe(
      item_of(step, Fluxion::Executor::BinstallerExecutor.new), runner)

    status.as(Fluxion::InstallationStatus::Unknown).reason.should contain("/nope/binstaller.yaml")
    runner.commands.should be_empty
  end

  it "steps aside for the step's own probeCommand" do
    step = Fluxion::BinstallerProfileStep.new("binaries", "/tmp/b.yaml", probe_command: "command -v nvim")
    item = item_of(step, Fluxion::Executor::BinstallerExecutor.new)

    Fluxion::Executor::BinstallerProbe.new.supports?(item).should be_false
    Fluxion::Executor::ConfiguredProbeCommand.new.supports?(item).should be_true
  end
end

describe Fluxion::Executor::NerdFontsProbe do
  plan = ->(fonts : String) do
    <<-PLAN
      • Would install Hack from https://github.com/ryanoasis/nerd-fonts/releases/latest/download/Hack.zip into #{fonts}/Hack
      • Would install FiraCode from https://github.com/ryanoasis/nerd-fonts/releases/latest/download/FiraCode.zip into #{fonts}/FiraCode
      ↻ Would refresh font cache for #{fonts}
      PLAN
  end

  probe = ->(config : String, text : String) do
    step = Fluxion::NerdFontsStep.new("fonts", config)
    runner = runner_answering("nerd-fonts-installer", text)
    {Fluxion::Executor::NerdFontsProbe.new.probe(item_of(step, Fluxion::Executor::NerdFontsExecutor.new), runner), runner}
  end

  it "is installed when every family's directory holds a font" do
    with_directory do |root|
      config = File.join(root, "fonts.yaml")
      File.write(config, "")
      touch(File.join(root, "Hack/Hack-Regular.ttf"))
      touch(File.join(root, "FiraCode/FiraCode-Regular.ttf"))

      status, runner = probe.call(config, plan.call(root))

      status.should be_a(Fluxion::InstallationStatus::InstalledByProbe)
      runner.argv.should eq([["/usr/bin/nerd-fonts-installer", "--config", config, "--dry-run"]])
    end
  end

  it "is not installed when a family is missing" do
    with_directory do |root|
      config = File.join(root, "fonts.yaml")
      File.write(config, "")
      touch(File.join(root, "Hack/Hack-Regular.ttf"))

      probe.call(config, plan.call(root))[0].should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end

  it "does not take an empty directory for an installed family" do
    # What an install interrupted between mkdir and unzip leaves behind.
    with_directory do |root|
      config = File.join(root, "fonts.yaml")
      File.write(config, "")
      touch(File.join(root, "Hack/Hack-Regular.ttf"))
      Dir.mkdir_p(File.join(root, "FiraCode"))

      probe.call(config, plan.call(root))[0].should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end

  it "is unknown when the plan names no family" do
    with_directory do |root|
      config = File.join(root, "fonts.yaml")
      File.write(config, "")

      probe.call(config, "nothing to do\n")[0].should be_a(Fluxion::InstallationStatus::Unknown)
    end
  end
end

describe Fluxion::Executor::DotbotProbe do
  probe = ->(config : String, text : String, exit_code : Int32) do
    step = Fluxion::DotbotStep.new("dots", config)
    runner = runner_answering("dotbot", text, exit_code)
    {Fluxion::Executor::DotbotProbe.new.probe(item_of(step, Fluxion::Executor::DotbotExecutor.new), runner), runner}
  end

  it "is installed when dotbot's dry run has nothing left to do" do
    with_directory do |root|
      config = File.join(root, "install.conf.yaml")
      File.write(config, "")

      status, runner = probe.call(config,
        "step  Starting dry-run with 6 task(s), 1 config file(s), base #{root}\n", 0)

      status.should be_a(Fluxion::InstallationStatus::InstalledByProbe)
      # `shell` directives are left out: dotbot would "run" them every time,
      # and they would make any config that has one permanently missing.
      runner.argv.should eq([["/usr/bin/dotbot", "--config-file", config, "--dry-run", "--except", "shell"]])
    end
  end

  it "is not installed when dotbot would change something" do
    with_directory do |root|
      config = File.join(root, "install.conf.yaml")
      File.write(config, "")
      text = "step  Starting dry-run with 6 task(s)\nstep  Would remove ~/.zshrc\nstep  Would create symlink ~/.zshrc -> #{root}/.zshrc\n"

      probe.call(config, text, 0)[0].should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end

  it "is unknown, with dotbot's last word, when the dry run itself fails" do
    with_directory do |root|
      config = File.join(root, "install.conf.yaml")
      File.write(config, "")
      text = "warn  Nonexistent target ~/.x -> nope\nerror Some links were not successfully set up\nerror Some tasks were not executed successfully\n"

      status = probe.call(config, text, 1)[0]
      status.as(Fluxion::InstallationStatus::Unknown).reason.should contain("Some tasks were not executed successfully")
    end
  end

  it "answers for each config of a list on its own" do
    with_directory do |root|
      shared = File.join(root, "install.conf.yaml")
      overlay = File.join(root, "arch.conf.yaml")
      File.write(shared, "")
      File.write(overlay, "")
      step = Fluxion::DotbotStep.new("dots", [shared, overlay])
      runner = Fluxion::Executor::FakeShellRunner.new.available("dotbot")
        .on(overlay, 0, "step  Would create symlink ~/system-update.sh -> #{root}/update.sh\n")
      executor = Fluxion::Executor::DotbotExecutor.new
      probe_under_test = Fluxion::Executor::DotbotProbe.new

      probe_under_test.probe(item_of(step, executor, 0), runner).should be_a(Fluxion::InstallationStatus::InstalledByProbe)
      probe_under_test.probe(item_of(step, executor, 1), runner).should be_a(Fluxion::InstallationStatus::NotInstalled)
    end
  end
end

describe Fluxion::Executor::ProbeRegistry do
  it "has an answer for every delegated kind" do
    registry = Fluxion::Executor::ProbeRegistry.default
    {
      Fluxion::BinstallerProfileStep.new("b", "/tmp/b.yaml") => Fluxion::Executor::BinstallerExecutor.new,
      Fluxion::NerdFontsStep.new("f", "/tmp/f.yaml")         => Fluxion::Executor::NerdFontsExecutor.new,
      Fluxion::DotbotStep.new("d", "/tmp/d.yaml")            => Fluxion::Executor::DotbotExecutor.new,
    }.each do |step, executor|
      registry.probes.any?(&.supports?(item_of(step, executor))).should be_true
    end
  end
end
