require "../spec_helper"

private HEADER = <<-YAML
  apiVersion: fluxion.dev/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: test
  spec:

  YAML

private def profile(spec : String) : String
  HEADER + spec.lines.map { |line| "  #{line}" }.join('\n') + "\n"
end

private def parsed(spec : String) : ProfileHelpers::Parsed
  ProfileHelpers.parse(profile(spec), ProfileHelpers.arch_host)
end

private def expanded(spec : String) : YAML::Any
  diagnostics = Fluxion::DiagnosticCollector.new
  Fluxion::Config::Sugar.expand(YAML.parse(profile(spec)), diagnostics).document
end

describe Fluxion::Config::Sugar do
  describe "a kind written as a key" do
    it "puts a list in the kind's list field" do
      result = parsed(<<-SPEC)
        phases:
          - name: base
            steps:
              - name: cli
                pacman-packages: [git, zsh]
        SPEC

      result.errors.should be_empty
      result.step("cli").as(Fluxion::PackagesStep).packages.should eq(%w[git zsh])
    end

    it "is the same profile as the long form" do
      short = expanded(<<-SPEC)
        phases:
          - name: base
            steps:
              - name: cli
                when: {distribution: arch}
                pacman-packages: [git, zsh]
        SPEC
      long = YAML.parse(profile(<<-SPEC))
        phases:
          - name: base
            steps:
              - name: cli
                when: {distribution: arch}
                kind: pacman-packages
                spec:
                  packages: [git, zsh]
        SPEC

      short.should eq(long)
    end

    it "takes an object as the spec, a scalar as a list of one, and nothing as no spec" do
      result = parsed(<<-SPEC)
        phases:
          - name: base
            steps:
              - name: clock
                system-setting: {timezone: Europe/Kyiv}
              - name: one
                pacman-packages: git
              - name: reload
                shell-reload:
        SPEC

      result.errors.should be_empty
      result.step("clock").as(Fluxion::SystemSettingStep).timezone.should eq("Europe/Kyiv")
      result.step("one").as(Fluxion::PackagesStep).packages.should eq(%w[git])
      result.step("reload").kind.should eq("shell-reload")
    end

    it "keeps the shell-expression rules for an expanded commands step" do
      # Expansion runs before interpolation, so `${...}` in a command is
      # still the shell's and a profile variable there is still refused.
      result = parsed(<<-SPEC)
        vars: {dir: /tmp}
        phases:
          - name: base
            steps:
              - name: run
                commands: ['echo ${HOME:-none}', 'ls ${dir}']
        SPEC

      result.error_messages.size.should eq(1)
      result.error_messages.first.should contain("cannot interpolate ${dir} inside a shell expression")
    end

    it "refuses a list for a kind with no list at its centre" do
      parsed(<<-SPEC).error_messages.first.should contain("must be an object: system-setting has no list shorthand")
        phases:
          - name: base
            steps:
              - name: clock
                system-setting: [Europe/Kyiv]
        SPEC
    end

    it "refuses a kind key next to kind or spec, and two kind keys" do
      messages = parsed(<<-SPEC).error_messages
        phases:
          - name: base
            steps:
              - name: a
                kind: pacman-packages
                pacman-packages: [git]
              - name: b
                pacman-packages: [git]
                flatpak-packages: [org.example.App]
        SPEC

      messages.should contain("error spec.phases[0].steps[0]: has both 'kind' and the shorthand key " \
                              "'pacman-packages' (write either 'pacman-packages: ...' or kind and spec, not both)")
      messages.should contain("error spec.phases[0].steps[1]: names more than one kind: " \
                              "pacman-packages, flatpak-packages (a step is one kind; split it)")
    end

    it "says a misspelt kind key is a kind, not an unknown field of a step" do
      messages = parsed(<<-SPEC).error_messages
        phases:
          - name: base
            steps:
              - name: a
                pacman-package: [git]
        SPEC

      messages.should contain("error spec.phases[0].steps[0].['pacman-package']: is not a step kind " \
                              "(Did you mean 'pacman-packages'?)")
    end
  end

  describe "a step without a name" do
    it "is named after its phase and kind, in either form" do
      result = parsed(<<-SPEC)
        phases:
          - name: base
            steps:
              - pacman-packages: [git]
              - kind: flatpak-packages
                spec:
                  apps: [org.example.App]
        SPEC

      result.errors.should be_empty
      result.profile.steps.map(&.name).should eq(%w[base-pacman-packages base-flatpak-packages])
    end

    it "refuses a second unnamed step of the same kind rather than numbering it" do
      # A numbered name would change when a step is inserted above it, and
      # the name is what state is recorded under.
      messages = parsed(<<-SPEC).error_messages
        phases:
          - name: base
            steps:
              - pacman-packages: [git]
              - pacman-packages: [zsh]
        SPEC

      messages.should contain("error spec.phases[0].steps[1]: needs a name: phase 'base' already has an unnamed " \
                              "pacman-packages step (an unnamed step is called 'base-pacman-packages', and step names are unique)")
    end
  end

  describe "spec.steps" do
    it "is a phase named default" do
      result = parsed(<<-SPEC)
        steps:
          - pacman-packages: [git]
        SPEC

      result.errors.should be_empty
      result.profile.phases.map(&.name).should eq(%w[default])
      result.profile.steps.map(&.name).should eq(%w[default-pacman-packages])
    end

    it "comes before the declared phases, which may depend on it" do
      result = parsed(<<-SPEC)
        steps:
          - pacman-packages: [git]
        phases:
          - name: later
            dependsOn: [default]
            steps:
              - name: note
                manual: {message: done}
        SPEC

      result.errors.should be_empty
      result.profile.ordered_phases.map(&.name).should eq(%w[default later])
    end

    it "reports a mistake at the path that was written" do
      messages = parsed(<<-SPEC).error_messages
        steps:
          - name: bad
            pacman-packages: ["-x"]
        phases:
          - name: later
            steps:
              - name: worse
                kind: nonsense
        SPEC

      messages.should contain("error spec.steps[0].spec.packages[0]: package name must not be interpreted as an option: -x")
      messages.should contain("error spec.phases[0].steps[0].kind: unsupported step kind 'nonsense'")
    end

    it "refuses a default phase declared both ways" do
      messages = parsed(<<-SPEC).error_messages
        steps:
          - pacman-packages: [git]
        phases:
          - name: default
            steps:
              - name: x
                manual: {message: hi}
        SPEC

      messages.first.should contain("spec.steps: is shorthand for a phase named 'default', which spec.phases declares as well")
    end
  end
end

describe "a profile with less ceremony" do
  it "accepts either apiVersion and names both when it is neither" do
    %w[fluxion.dev/v1alpha1 initkit.io/v1alpha1].each do |version|
      yaml = profile("steps:\n  - pacman-packages: [git]").sub("fluxion.dev/v1alpha1", version)
      ProfileHelpers.parse(yaml, ProfileHelpers.arch_host).errors.should be_empty
    end

    yaml = profile("steps:\n  - pacman-packages: [git]").sub("fluxion.dev/v1alpha1", "fluxion.io/v1")
    ProfileHelpers.parse(yaml, ProfileHelpers.arch_host).error_messages
      .should contain("error apiVersion: must be 'fluxion.dev/v1alpha1' or 'initkit.io/v1alpha1' but was 'fluxion.io/v1'")
  end

  it "infers spec.target from the host when it is left out" do
    result = parsed("steps:\n  - pacman-packages: [git]")

    result.errors.should be_empty
    result.profile.target.distribution.should eq(Fluxion::Distribution::Arch)
  end

  it "still holds a step to a target that is declared" do
    yaml = profile("target: {os: {distribution: fedora}}\nsteps:\n  - pacman-packages: [git]")

    ProfileHelpers.parse(yaml, ProfileHelpers.arch_host).error_messages
      .should contain("error spec.steps[0].kind: package manager pacman is not valid for target fedora (expected dnf)")
  end

  it "asks for a target on a host it cannot name" do
    result = ProfileHelpers.parse(profile("steps:\n  - name: x\n    manual: {message: hi}"), ProfileHelpers.unknown_host)

    result.error_messages.first.should contain("spec.target: spec.target is required")
  end

  describe "enabled: false" do
    it "leaves a step out and says so, having still validated it" do
      result = parsed(<<-SPEC)
        steps:
          - name: dropped
            enabled: false
            pacman-packages: [git]
          - name: broken
            enabled: false
            pacman-packages: ["-x"]
          - name: kept
            pacman-packages: [zsh]
        SPEC

      result.profile.steps.map(&.name).should eq(%w[kept])
      result.profile.skipped_plan_entries.map { |entry| {entry.name, entry.reason} }
        .should contain({"dropped", "disabled (enabled: false)"})
      result.error_messages.should eq(["error spec.steps[1].spec.packages[0]: package name must not be interpreted as an option: -x"])
    end

    it "leaves a whole phase out" do
      result = parsed(<<-SPEC)
        phases:
          - name: extras
            enabled: false
            steps:
              - name: games
                pacman-packages: [steam]
          - name: base
            steps:
              - name: cli
                pacman-packages: [git]
        SPEC

      result.errors.should be_empty
      result.profile.steps.map(&.name).should eq(%w[cli])
      result.profile.skipped_plan_entries.first.reason.should eq("phase extras disabled (enabled: false)")
    end
  end
end
