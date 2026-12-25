require "../spec_helper"

private BASE = <<-YAML
  apiVersion: fluxion.dev/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: workstation
  spec:
    vars:
      editor: vim
    phases:
      - name: packages
        steps:
          - name: cli
            pacman-packages: [git, zsh]
          - name: desktop
            pacman-packages: [firefox]

  YAML

private def overlay(name : String, spec : String) : String
  header = "apiVersion: fluxion.dev/v1alpha1\nkind: ProfileOverlay\nmetadata:\n  name: #{name}\nspec:\n"
  header + spec.lines.map { |line| "  #{line}" }.join('\n') + "\n"
end

private def packages(result : ProfileHelpers::Parsed, step : String) : Array(String)
  result.step(step).as(Fluxion::PackagesStep).packages
end

describe Fluxion::Config::Composer do
  describe "a directory" do
    it "merges every yaml file in name order into one profile" do
      result = ProfileHelpers.compose({
        "10-base.yaml"    => BASE,
        "20-laptop.yaml"  => overlay("laptop", "phases:\n  - name: packages\n    steps:\n      - name: power\n        pacman-packages: [tlp]"),
        "30-extra.yml"    => overlay("extra", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        spec:\n          packages: [fzf]"),
        "notes.txt"       => "not yaml",
        ".hidden.yaml"    => "kind: Nonsense",
        "files/tool.yaml" => "apiVersion: other.tool/v1\nkind: Config",
      })

      result.errors.should be_empty
      result.profile.name.should eq("workstation")
      result.profile.steps.map(&.name).should eq(%w[cli desktop power])
      packages(result, "cli").should eq(%w[git zsh fzf])
    end

    it "does not depend on which file holds the profile" do
      result = ProfileHelpers.compose({
        "a-laptop.yaml" => overlay("laptop", "steps:\n  - name: power\n    pacman-packages: [tlp]"),
        "z-base.yaml"   => BASE,
      })

      result.errors.should be_empty
      result.profile.phases.map(&.name).should eq(%w[packages default])
    end

    it "refuses a yaml file that is not a Fluxion document" do
      expect_raises(Fluxion::ConfigError, /tool\.yaml: unsupported kind 'Config'; expected WorkstationProfile or ProfileOverlay/) do
        ProfileHelpers.compose({"base.yaml" => BASE, "tool.yaml" => "apiVersion: other.tool/v1\nkind: Config"})
      end
    end

    it "refuses a directory with no yaml in it" do
      expect_raises(Fluxion::ConfigError, "the directory holds no *.yaml or *.yml files") do
        ProfileHelpers.compose({"readme.txt" => "hello"})
      end
    end
  end

  describe "several documents" do
    it "reads a profile and its overlays from one file" do
      file = BASE + "---\n" + overlay("extra", "vars:\n  editor: nvim\nsteps:\n  - name: more\n    pacman-packages: [bat]")
      result = ProfileHelpers.compose({"all.yaml" => file}, ["all.yaml"])

      result.errors.should be_empty
      result.profile.steps.map(&.name).should eq(%w[cli desktop more])
    end

    it "takes more than one -c, in the order given" do
      result = ProfileHelpers.compose({
        "base.yaml"   => BASE,
        "work/a.yaml" => overlay("a", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        spec: {packages: [a]}"),
        "home/b.yaml" => overlay("b", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        spec: {packages: [b]}"),
      }, ["base.yaml", "home/b.yaml", "work/a.yaml"])

      packages(result, "cli").should eq(%w[git zsh b a])
    end

    it "refuses two profiles, naming both" do
      other = BASE.sub("name: workstation", "name: other")
      expect_raises(Fluxion::ConfigError,
        /2 WorkstationProfile documents: 'workstation' \(.*a\.yaml\), 'other' \(.*b\.yaml\); a plan is built from exactly one/) do
        ProfileHelpers.compose({"a.yaml" => BASE, "b.yaml" => other})
      end
    end

    it "refuses overlays with nothing to patch" do
      expect_raises(Fluxion::ConfigError, /no WorkstationProfile among the documents given, only ProfileOverlay 'x'/) do
        ProfileHelpers.compose({"x.yaml" => overlay("x", "vars: {a: b}")})
      end
    end

    it "refuses two overlays of one name" do
      expect_raises(Fluxion::ConfigError, /ProfileOverlay 'x' is declared 2 times: .*a\.yaml, .*b\.yaml/) do
        ProfileHelpers.compose({"base.yaml" => BASE, "a.yaml" => overlay("x", "vars: {a: b}"), "b.yaml" => overlay("x", "vars: {a: c}")})
      end
    end
  end

  describe "spec.include" do
    it "pulls in the overlays it lists, before any other, using host facts in the path" do
      host = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
        distribution_id: "arch", hostname: "thinkpad")
      base = BASE.sub("  vars:", "  include:\n    - ./hosts/${host.hostname}.yaml\n  vars:")
      result = ProfileHelpers.compose({
        "base.yaml"           => base,
        "hosts/thinkpad.yaml" => overlay("thinkpad", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        spec: {packages: [tlp]}"),
        "hosts/tower.yaml"    => overlay("tower", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        spec: {packages: [steam]}"),
        "late.yaml"           => overlay("late", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        spec: {packages: [late]}"),
      }, ["base.yaml", "late.yaml"], host)

      result.errors.should be_empty
      packages(result, "cli").should eq(%w[git zsh tlp late])
    end

    it "fails on a missing file unless it is marked optional" do
      required = BASE.sub("  vars:", "  include: [./hosts/nowhere.yaml]\n  vars:")
      optional = BASE.sub("  vars:", "  include:\n    - {path: ./hosts/nowhere.yaml, optional: true}\n  vars:")

      ProfileHelpers.compose({"base.yaml" => required}).error_messages.first
        .should match(/\Aerror spec\.include\[0\]: file does not exist: .*hosts\/nowhere\.yaml/)

      result = ProfileHelpers.compose({"base.yaml" => optional})
      result.errors.should be_empty
      result.profile.skipped_plan_entries.map(&.kind).should eq(%w[include])
    end

    it "reads a file once when the directory supplies it too" do
      base = BASE.sub("  vars:", "  include: [./extra.yaml]\n  vars:")
      result = ProfileHelpers.compose({
        "base.yaml"  => base,
        "extra.yaml" => overlay("extra", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        spec: {packages: [fzf]}"),
      })

      result.errors.should be_empty
      packages(result, "cli").should eq(%w[git zsh fzf])
    end

    it "applies an included file where the include lists it, whatever the directory's order" do
      # The directory supplies both files first, in name order. They used to
      # stay there, so `30-site` was applied after `20-common` and won.
      base = BASE.sub("  vars:", "  include: [./30-site.yaml, ./20-common.yaml]\n  vars:")
      files = {
        "10-base.yaml"   => base,
        "20-common.yaml" => overlay("common", "vars: {editor: common}"),
        "30-site.yaml"   => overlay("site", "vars: {editor: site}"),
        "40-last.yaml"   => overlay("last", "vars: {pager: less}"),
      }

      from_directory = ProfileHelpers.with_files(files) do |directory|
        Fluxion::Config::Loader.load_composed([directory], ProfileHelpers.arch_host)
      end
      from_directory.diagnostics.should be_empty
      from_directory.composition.members.map(&.name).should eq(%w[workstation site common last])
      Fluxion::Config::Tree.text(from_directory.composition.document.dig("spec", "vars", "editor")).should eq("common")
    end

    it "takes a file listed twice once" do
      base = BASE.sub("  vars:", "  include: [./extra.yaml, ./extra.yaml]\n  vars:")
      result = ProfileHelpers.compose({"base.yaml" => base, "extra.yaml" => overlay("extra", "vars: {a: b}")})
      result.errors.should be_empty
    end

    it "refuses to include a second profile, and an include inside an overlay" do
      base = BASE.sub("  vars:", "  include: [./other.yaml]\n  vars:")
      expect_raises(Fluxion::ConfigError, /other\.yaml: is included by .*base\.yaml and must be a ProfileOverlay/) do
        ProfileHelpers.compose({"base.yaml" => base, "sub/other.yaml" => BASE, "other.yaml" => BASE}, ["base.yaml"])
      end

      nested = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => overlay("x", "include: [./y.yaml]")})
      nested.error_messages.should contain("error x.yaml: spec.include: is only read from the WorkstationProfile " \
                                           "(list this overlay's companions in the profile's spec.include)")
    end
  end

  describe "an overlay's when" do
    laptop = overlay("laptop", "when: {chassis: laptop}\nphases:\n  - name: packages\n    steps:\n      - name: power\n        pacman-packages: [tlp]")

    it "merges the overlay only on a host it matches" do
      on_laptop = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
        distribution_id: "arch", chassis: "laptop")
      on_desktop = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
        distribution_id: "arch", chassis: "desktop")
      files = {"base.yaml" => BASE, "laptop.yaml" => laptop}

      ProfileHelpers.compose(files, host: on_laptop).profile.steps.map(&.name).should eq(%w[cli desktop power])

      skipped = ProfileHelpers.compose(files, host: on_desktop)
      skipped.errors.should be_empty
      skipped.profile.steps.map(&.name).should eq(%w[cli desktop])
      skipped.profile.skipped_plan_entries.map { |entry| {entry.name, entry.kind, entry.reason} }
        .should eq([{"laptop", "overlay", "when.chassis is desktop, needs laptop"}])
    end

    it "still validates an overlay this host skips" do
      broken = overlay("fedora", "when: {distribution: fedora}\nphases:\n  - name: packages\n    steps:\n" \
                                 "      - name: rpm\n        dnf-packages: [\"-x\"]\n      - name: cli\n        kind: dnf-packages")
      result = ProfileHelpers.compose({"base.yaml" => BASE, "fedora.yaml" => broken})

      result.error_messages.size.should eq(2)
      result.error_messages[0].should start_with("error fedora.yaml: spec.phases[0].steps[1]: declares step 'cli' as dnf-packages, " \
                                                 "but it is pacman-packages (base.yaml)")
      result.error_messages[1].should start_with("error fedora.yaml: spec.phases[0].steps[0].spec.packages[0]: " \
                                                 "package name must not be interpreted as an option: -x")
      result.error_messages[1].should contain("found in overlay 'fedora', which this host skips (when.distribution is arch, needs fedora)")
    end

    it "does not try a skipped overlay on top of one it can never be merged with" do
      # Each adds an unnamed step of one kind, so each alone is valid and the
      # two together would clash over the generated name. No host merges
      # both, and the trial that did failed validation on every one of them.
      amd = overlay("gpu-amd", "when: {gpu: amd}\nphases:\n  - name: packages\n    steps:\n      - pacman-packages: [vulkan-radeon]")
      nvidia = overlay("gpu-nvidia", "when: {gpu: nvidia}\nphases:\n  - name: packages\n    steps:\n      - pacman-packages: [nvidia-dkms]")
      on_amd = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
        distribution_id: "arch", gpus: ["amd"])

      result = ProfileHelpers.compose({"base.yaml" => BASE, "gpu-amd.yaml" => amd, "gpu-nvidia.yaml" => nvidia}, host: on_amd)

      result.error_messages.should be_empty
      result.profile.steps.map(&.name).should eq(%w[cli desktop packages-pacman-packages])
    end

    it "does not hold a skipped overlay to what another skipped overlay gives it to patch" do
      laptop_power = overlay("laptop", "when: {chassis: laptop}\nphases:\n  - name: packages\n    steps:\n      - name: power\n        pacman-packages: [tlp]")
      thinkpad = overlay("thinkpad", "when: {hostname: thinkpad}\nphases:\n  - name: packages\n    steps:\n      - name: power\n        spec: {packages: [tp_smapi]}")

      result = ProfileHelpers.compose({"base.yaml" => BASE, "laptop.yaml" => laptop_power, "thinkpad.yaml" => thinkpad})
      result.error_messages.should be_empty
    end

    it "does not hold a skipped overlay for another distribution to this profile's target" do
      fedora = overlay("fedora", "when: {distribution: fedora}\nsteps:\n  - name: rpm\n    dnf-packages: [htop]")
      ProfileHelpers.compose({"base.yaml" => BASE, "fedora.yaml" => fedora}).errors.should be_empty
    end

    it "refuses a guard on a command, which cannot be answered at load" do
      result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => overlay("x", "when: {commands: [paru]}\nvars: {a: b}")})

      result.error_messages.first.should start_with("error x.yaml: spec.when: cannot test for a command")
    end

    it "fails closed on a guard it cannot read" do
      result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => overlay("x", "when: {chasis: laptop}\nvars: {a: b}")})

      result.error_messages.should contain("error x.yaml: spec.when.chasis: unknown field 'chasis' (did you mean 'chassis'?)")
    end
  end
end

describe Fluxion::Config::Overlay do
  it "merges objects, appends lists and replaces scalars" do
    patch = overlay("x", <<-SPEC)
      vars:
        editor: nvim
        pager: less
      policy:
        continueOnError: true
      phases:
        - name: packages
          description: all of them
          dependsOn: [extras]
          steps:
            - name: cli
              description: command line
              spec:
                packages: [fzf]
        - name: extras
          steps:
            - name: fonts
              pacman-packages: [noto-fonts]
      SPEC
    result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => patch})

    result.errors.should be_empty
    packages(result, "cli").should eq(%w[git zsh fzf])
    result.step("cli").description.should eq("command line")
    result.profile.phase?("packages").not_nil!.depends_on.should eq(%w[extras])
    result.profile.policy.continue_on_error.should be_true
    result.profile.phases.map(&.name).should eq(%w[packages extras])
  end

  it "lets an overlay's var replace the profile's" do
    base = BASE.sub("pacman-packages: [firefox]", "pacman-packages: ['${editor}']")
    result = ProfileHelpers.compose({"base.yaml" => base, "x.yaml" => overlay("x", "vars: {editor: nvim}")})

    packages(result, "desktop").should eq(%w[nvim])
  end

  it "turns a step off with enabled: false" do
    patch = overlay("x", "phases:\n  - name: packages\n    steps:\n      - name: desktop\n        enabled: false")
    result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => patch})

    result.errors.should be_empty
    result.profile.steps.map(&.name).should eq(%w[cli])
    result.profile.skipped_plan_entries.map(&.name).should eq(%w[desktop])
  end

  it "removes a key with null" do
    base = BASE.sub("        - name: cli\n", "        - name: cli\n          when: {distribution: fedora}\n")
    patch = overlay("x", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        when:")

    ProfileHelpers.compose({"base.yaml" => base}).profile.steps.map(&.name).should eq(%w[desktop])
    ProfileHelpers.compose({"base.yaml" => base, "x.yaml" => patch}).profile.steps.map(&.name).should eq(%w[cli desktop])
  end

  it "refuses a patch of a step the phase does not have" do
    patch = overlay("x", "phases:\n  - name: packages\n    steps:\n      - name: clu\n        spec: {packages: [fzf]}")
    result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => patch})

    result.error_messages.should eq(["error x.yaml: spec.phases[0].steps[0]: patches step 'clu', which phase " \
                                     "'packages' does not declare (did you mean 'cli'?)"])
  end

  it "refuses to change a step's kind" do
    patch = overlay("x", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        flatpak-packages: [org.example.App]")
    result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => patch})

    result.error_messages.first.should start_with("error x.yaml: spec.phases[0].steps[0]: declares step 'cli' as " \
                                                  "flatpak-packages, but it is pacman-packages (base.yaml)")
  end

  it "refuses an unnamed step that would land on an existing one" do
    base = BASE.sub("        - name: cli\n          pacman", "        - pacman")
    patch = overlay("x", "phases:\n  - name: packages\n    steps:\n      - pacman-packages: [fzf]")
    result = ProfileHelpers.compose({"base.yaml" => base, "x.yaml" => patch})

    result.error_messages.should eq(["error x.yaml: spec.phases[0].steps[0]: has no name and would be called " \
                                     "'packages-pacman-packages', which is already a step (base.yaml) (name it to add a step, " \
                                     "or write 'name: packages-pacman-packages' to extend that one)"])
  end

  it "extends an unnamed step when the overlay names it explicitly" do
    base = BASE.sub("        - name: cli\n          pacman", "        - pacman")
    patch = overlay("x", "phases:\n  - name: packages\n    steps:\n      - name: packages-pacman-packages\n        spec: {packages: [fzf]}")
    result = ProfileHelpers.compose({"base.yaml" => base, "x.yaml" => patch})

    result.errors.should be_empty
    packages(result, "packages-pacman-packages").should eq(%w[git zsh fzf])
  end

  describe "where a mistake is reported" do
    it "names the overlay and the path written there, not the merged position" do
      patch = overlay("x", "steps:\n  - name: ok\n    pacman-packages: [fzf]\nphases:\n  - name: packages\n    steps:\n" \
                           "      - name: cli\n        spec:\n          packages: [ok, \"-bad\"]\n      - name: new\n        kind: nonsense")
      result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => patch})

      result.error_messages.should contain("error x.yaml: spec.phases[0].steps[0].spec.packages[1]: " \
                                           "package name must not be interpreted as an option: -bad")
      result.error_messages.should contain("error x.yaml: spec.phases[0].steps[1].kind: unsupported step kind 'nonsense'")
    end

    it "names the profile's file for the profile's own mistakes" do
      base = BASE.sub("[firefox]", "[\"-bad\"]")
      result = ProfileHelpers.compose({"base.yaml" => base, "x.yaml" => overlay("x", "vars: {a: b}")})

      result.error_messages.should eq(["error base.yaml: spec.phases[0].steps[1].spec.packages[0]: " \
                                       "package name must not be interpreted as an option: -bad"])
    end

    it "says which file first declared a duplicated step" do
      patch = overlay("x", "steps:\n  - name: cli\n    pacman-packages: [fzf]")
      result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => patch})

      result.error_messages.should eq(["error x.yaml: spec.steps[0].name: duplicates step 'cli' first declared at " \
                                       "base.yaml: spec.phases[0].steps[0].name"])
    end

    it "reports an unknown field of an overlay" do
      patch = overlay("x", "vras: {a: b}").sub("metadata:", "extra: 1\nmetadata:")
      result = ProfileHelpers.compose({"base.yaml" => BASE, "x.yaml" => patch})

      result.error_messages.should contain("error x.yaml: extra: unknown field 'extra' (accepted here: apiVersion, kind, metadata, spec)")
      result.error_messages.should contain("error x.yaml: spec.vras: unknown field 'vras' (did you mean 'vars'?)")
    end
  end

  describe "where a diagnostic points" do
    it "names the line of a mistake in a single file, shorthand included" do
      result = ProfileHelpers.parse(<<-YAML, ProfileHelpers.arch_host)
        apiVersion: fluxion.dev/v1alpha1
        kind: WorkstationProfile
        metadata:
          name: lines
        spec:
          polcy: {}
          steps:
            - name: tools
              pacman-packages: [git]
            - name: broken
              kind: commands
              spec:
                commands:
                  - {run: "true", sudoo: true}
        YAML

      placed = result.errors.to_h { |error| {error.path, {error.line, error.column}} }
      placed["spec.polcy"].should eq({6, 3})
      placed["spec.steps[1].spec.commands[0].sudoo"].should eq({14, 27})
    end

    it "points at the nearest thing that was written when the path itself was not" do
      # `packages` is required and missing: the step's spec is where to look.
      result = ProfileHelpers.parse(ProfileHelpers.manifest("- name: tools\n  kind: pacman-packages\n  spec:\n    timeout: 5m"))
      missing = result.errors.find!(&.path.ends_with?("spec.packages"))
      missing.position.should_not be_nil
    end

    it "counts lines in the file that holds the mistake when there are several" do
      overlay = overlay("extra", "phases:\n  - name: packages\n    steps:\n      - name: cli\n        spec:\n          pakages: [fzf]")
      result = ProfileHelpers.with_files({"base.yaml" => BASE, "extra.yaml" => overlay}) do |directory|
        Fluxion::Config::Loader.load_composed([directory], ProfileHelpers.arch_host)
      end

      found = result.diagnostics.find!(&.message.includes?("unknown field 'pakages'"))
      found.path.should end_with("extra.yaml: spec.phases[0].steps[0].spec.pakages")
      {found.line, found.column}.should eq({11, 13})
    end
  end
end
