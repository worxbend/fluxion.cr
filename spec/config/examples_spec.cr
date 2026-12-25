require "../spec_helper"

# The shipped example profiles are the port's end-to-end check: they exercise
# every step kind against the real schema rather than a hand-written fragment,
# so a regression in any parser shows up here first.
describe "example profiles" do
  root = File.expand_path(File.join(__DIR__, "..", "..", "examples"))
  examples = (Dir.glob(File.join(root, "*.yaml")) + Dir.glob(File.join(root, "registry", "profiles", "*.yaml"))).sort

  it "ships examples to parse" do
    examples.should_not be_empty
  end

  examples.each do |path|
    name = File.basename(path)

    it "parses #{name} without errors" do
      document = Fluxion::Config::Loader.read(path)
      context = Fluxion::Config::Context.new(File.dirname(path), ProfileHelpers.fedora_host)
      profile = Fluxion::Config::Loader.parse(context, document, path)

      context.diagnostics.errors.map(&.to_s).should be_empty
      profile.name.should_not be_empty

      # One schema means one shape: every example declares named phases, and
      # every phase earns its place by holding steps or explaining why it has
      # none.
      profile.phases.should_not be_empty
      profile.phases.each(&.name.should_not(be_empty))
      profile.ordered_phases.size.should eq(profile.phases.size)
    end
  end

  it "selects different work on different hosts" do
    path = File.join(root, "workstation-fedora.yaml")
    pending! "workstation-fedora.yaml is not present" unless File.exists?(path)

    document = Fluxion::Config::Loader.read(path)

    on_fedora = Fluxion::Config::Context.new(File.dirname(path), ProfileHelpers.fedora_host)
    fedora = Fluxion::Config::Loader.parse(on_fedora, document, path)

    on_arch = Fluxion::Config::Context.new(File.dirname(path), ProfileHelpers.arch_host)
    arch = Fluxion::Config::Loader.parse(on_arch, document, path)

    # A Fedora profile run on Arch should select strictly less work, and say
    # so rather than silently dropping it.
    arch.steps.size.should be < fedora.steps.size
    arch.skipped_plan_entries.size.should be > fedora.skipped_plan_entries.size
    arch.skipped_plan_entries.each(&.reason.should_not(be_empty))
  end

  it "reaches a wide spread of step kinds across the examples" do
    kinds = Set(String).new
    examples.each do |path|
      document = Fluxion::Config::Loader.read(path)
      context = Fluxion::Config::Context.new(File.dirname(path), ProfileHelpers.fedora_host)
      Fluxion::Config::Loader.parse(context, document, path).steps.each { |step| kinds << step.kind }
    end

    # `binstaller-profile` replaced `compiled-binary` here: installing a binary
    # is delegated now, so the examples must exercise the delegated path.
    %w[packages flatpak shell-command binstaller-profile].each do |kind|
      kinds.should contain(kind)
    end
  end

  it "orders every example's phases without a cycle" do
    # `dependsOn` is new to these files; a cycle would only surface at plan
    # time, which is after the profile has already been called valid.
    examples.each do |path|
      document = Fluxion::Config::Loader.read(path)
      context = Fluxion::Config::Context.new(File.dirname(path), ProfileHelpers.fedora_host)
      profile = Fluxion::Config::Loader.parse(context, document, path)

      ordered = profile.ordered_phases.map(&.name)
      profile.phases.each do |phase|
        phase.depends_on.each do |dependency|
          ordered.index!(dependency).should be < ordered.index!(phase.name)
        end
      end
    end
  end
end

describe "delegated configs in the shipped examples" do
  root = File.expand_path(File.join(__DIR__, "..", "..", "examples"))
  examples = Dir.glob(File.join(root, "*.yaml")).sort

  it "resolve to files that exist" do
    # The profiles point at companion configs with relative paths. A typo would
    # only surface at apply time, on the machine, halfway through a bootstrap.
    missing = [] of String

    examples.each do |path|
      document = Fluxion::Config::Loader.read(path)
      context = Fluxion::Config::Context.new(File.dirname(path), ProfileHelpers.fedora_host)
      Fluxion::Config::Loader.parse(context, document, path).steps.each do |step|
        config = case step
                 when Fluxion::BinstallerProfileStep then step.config
                 when Fluxion::NerdFontsStep         then step.config
                 when Fluxion::DotbotStep            then step.config
                 end
        next unless config
        # A `~` path is the user's own and cannot be checked from here.
        next if config.starts_with?(Fluxion::Host.home)
        missing << "#{File.basename(path)} -> #{config}" unless File.file?(config)
      end
    end

    missing.should be_empty
  end

  # The whole-workstation example is one profile across a dozen files, and
  # what it comes to depends on the machine: these are the three machines its
  # files talk about.
  describe "cachyos-workstation/" do
    directory = File.join(root, "cachyos-workstation")
    workstation = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
      distribution_id: "cachyos", hostname: "tower", chassis: "desktop", gpus: ["amd"], virtualization: "none")
    step = ->(profile : Fluxion::Profile, name : String) { profile.steps.find! { |candidate| candidate.name == name } }

    it "is the Justfile's whole recipe on the owner's workstation" do
      loaded = Fluxion::Config::Loader.load_composed([directory], workstation)

      loaded.diagnostics.select(&.error?).map(&.to_s).should be_empty
      loaded.profile.ordered_phases.map(&.name).should eq(
        %w[system packages shell apps aur toolchains binaries fonts dotfiles dev-tools tmux session])
      # Everything that only a new login shows is the last thing that happens.
      loaded.profile.ordered_phases.last.restart_policy.should be_a(Fluxion::RestartPolicy::PromptLogout)

      names = loaded.profile.steps.map(&.name)
      names.should contain("gpu-amd")
      names.should_not contain("gpu-intel")
      names.should contain("system-monitor")
      # Off, as the scripts leave them: the AUR packages and `just install-obs`.
      names.should_not contain("obs-studio")
      names.should_not contain("aur-packages")
      loaded.profile.skipped_plan_entries.map(&.name).should contain("container")
      loaded.profile.skipped_plan_entries.map(&.name).should contain("./hosts/tower.yaml")

      clock = step.call(loaded.profile, "clock").as(Fluxion::SystemSettingStep)
      clock.local_rtc?.should be_false
      clock.ntp?.should be_true
      step.call(loaded.profile, "daemons").as(Fluxion::SystemdUnitStep).units.map(&.state)
        .should eq([Fluxion::SystemdState::Started, Fluxion::SystemdState::Started])
    end

    it "picks the other GPU's driver, and leaves out what only CachyOS packages" do
      host = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
        distribution_id: "arch", hostname: "thinkpad", chassis: "laptop", gpus: ["intel"], virtualization: "none")
      names = Fluxion::Config::Loader.load_composed([directory], host).profile.steps.map(&.name)

      names.should contain("gpu-intel")
      names.should_not contain("gpu-amd")
      names.should_not contain("system-monitor")
    end

    it "takes out what a container cannot do, and what the suite's container has no disk for" do
      host = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
        distribution_id: "cachyos", hostname: "e2e", chassis: "desktop", gpus: ["amd"], virtualization: "container")
      loaded = Fluxion::Config::Loader.load_composed([directory], host)

      loaded.diagnostics.select(&.error?).map(&.to_s).should be_empty
      names = loaded.profile.steps.map(&.name)
      clock = step.call(loaded.profile, "clock").as(Fluxion::SystemSettingStep)
      clock.local_rtc?.should be_false
      clock.ntp?.should be_nil
      names.should_not contain("daemons")
      enabled_only = step.call(loaded.profile, "daemons-enabled-only").as(Fluxion::SystemdUnitStep).units
      enabled_only.map(&.unit).should eq(%w[libvirtd.service docker.service])
      enabled_only.map(&.state).uniq!.should eq([Fluxion::SystemdState::Unchanged])
      # hosts/e2e.yaml, in both directions.
      names.should_not contain("browsers")
      names.should contain("productivity")
      names.should contain("obs-studio")
    end

    it "carries every package and application the scripts name, once" do
      profile = Fluxion::Config::Loader.load_composed([directory], workstation).profile
      pacman = profile.steps.compact_map(&.as?(Fluxion::PackagesStep))
        .select(&.package_manager.pacman?).flat_map(&.packages)
      flatpak = profile.steps.compact_map(&.as?(Fluxion::FlatpakStep)).flat_map(&.app_ids)

      pacman.should eq(pacman.uniq)
      flatpak.should eq(flatpak.uniq)
      # 00-system-update.sh and 02-base-packages.sh name 105 packages; three
      # no longer exist, this machine gets one of the two GPU packages, and
      # eight more replace installers of cli-tools.sh and install_golang.sh.
      pacman.size.should eq(105 - 3 - 1 + 8)
      # flatpak.sh has 58 lines: Dosage is there twice and Stacer has left Flathub.
      flatpak.size.should eq(58 - 2)
    end
  end

  # The directory example is one profile in four files, so it is loaded the
  # way `-c examples/composed/` loads it rather than file by file.
  describe "composed/" do
    directory = File.join(root, "composed")

    it "is the base alone on a machine no overlay selects" do
      host = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
        distribution_id: "arch", hostname: "tower", chassis: "desktop")
      loaded = Fluxion::Config::Loader.load_composed([directory], host)

      loaded.diagnostics.select(&.error?).map(&.to_s).should be_empty
      loaded.profile.steps.map(&.name).should eq(%w[cli])
      loaded.profile.steps.first.as(Fluxion::PackagesStep).packages.should eq(%w[tree bc])
      loaded.profile.skipped_plan_entries.map(&.name).sort!
        .should eq(%w[./hosts/tower.yaml cachyos laptop packages-flatpak-packages])
    end

    it "is every overlay and the host file on the laptop they describe" do
      host = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
        distribution_id: "cachyos", hostname: "thinkpad", chassis: "laptop")
      loaded = Fluxion::Config::Loader.load_composed([directory], host)

      loaded.diagnostics.select(&.error?).map(&.to_s).should be_empty
      loaded.profile.steps.map(&.name)
        .should eq(%w[cli packages-flatpak-packages firmware power power-management])
      loaded.profile.steps.first.as(Fluxion::PackagesStep).packages.should eq(%w[tree bc lsof])
      loaded.profile.skipped_plan_entries.should be_empty
    end
  end
end
