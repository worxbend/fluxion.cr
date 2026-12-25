require "../spec_helper"

# `ConditionParser` decides which steps run on which host — it is the logic
# behind every `when:` in every profile — and had no direct coverage.
private def parse(yaml : String)
  context = Fluxion::Config::Context.new(Dir.current)
  node = Fluxion::Config::Node.new(YAML.parse(yaml), "when")
  {Fluxion::Config::ConditionParser.parse(context, node), context.diagnostics}
end

private def facts(distribution : Fluxion::Distribution? = nil,
                  family : Fluxion::OsFamily? = nil,
                  version : String? = nil,
                  codename : String? = nil,
                  architecture : Fluxion::Architecture? = nil)
  Fluxion::HostFacts.new(distribution, family, distribution.try(&.config_name),
    version, codename, architecture)
end

describe Fluxion::Config::ConditionParser do
  describe "absent and malformed input" do
    it "returns no condition when the step declared no when block" do
      context = Fluxion::Config::Context.new(Dir.current)
      absent = Fluxion::Config::Node.new(nil, "when")

      Fluxion::Config::ConditionParser.parse(context, absent).should be_nil
      context.diagnostics.empty?.should be_true
    end

    it "rejects an empty when block" do
      # `when: {}` guards nothing while looking like a restriction — usually
      # what is left after the matchers under it were commented out.
      condition, diagnostics = parse("{}")

      condition.should be_nil
      diagnostics.errors.map(&.to_s).join.should contain("declares no condition")
    end

    it "rejects a when block that is not an object" do
      condition, diagnostics = parse("[a, b]")

      condition.should be_nil
      diagnostics.empty?.should be_false
    end

    it "rejects a when block whose fields are all unrecognised" do
      # A guard that matches everything is the opposite of a guard, so this
      # fails rather than silently selecting every host.
      condition, diagnostics = parse("somethingElse: true")

      condition.should be_nil
      diagnostics.empty?.should be_false
    end

    it "refuses the reserved condition fields rather than guessing" do
      %w[files vars expression].each do |field|
        condition, diagnostics = parse("#{field}: whatever")

        condition.should be_nil
        diagnostics.empty?.should be_false
      end
    end
  end

  describe "matcher shapes" do
    it "accepts a scalar" do
      condition, _ = parse("distribution: fedora")

      condition.should_not be_nil
      condition.not_nil!.matches?(facts(Fluxion::Distribution::Fedora)) { true }.should be_true
      condition.not_nil!.matches?(facts(Fluxion::Distribution::Arch)) { true }.should be_false
    end

    it "accepts a list" do
      condition, _ = parse("distributions: [fedora, arch]")

      subject = condition.not_nil!
      subject.matches?(facts(Fluxion::Distribution::Fedora)) { true }.should be_true
      subject.matches?(facts(Fluxion::Distribution::Arch)) { true }.should be_true
      subject.matches?(facts(Fluxion::Distribution::Debian)) { true }.should be_false
    end

    it "accepts the object forms the schema allows" do
      %w[oneOf equals value].each do |key|
        condition, diagnostics = parse("distribution:\n  #{key}: fedora")

        diagnostics.empty?.should be_true
        condition.not_nil!.matches?(facts(Fluxion::Distribution::Fedora)) { true }.should be_true
      end
    end

    it "treats os and osFamily as the same field" do
      %w[os osFamily].each do |key|
        condition, _ = parse("#{key}: debian")

        condition.not_nil!
          .matches?(facts(family: Fluxion::OsFamily::Debian)) { true }
          .should be_true
      end
    end
  end

  describe "command matchers" do
    it "requires every command in commands" do
      condition, _ = parse("commands: [git, curl]")
      subject = condition.not_nil!

      subject.matches?(facts) { |name| %w[git curl].includes?(name) }.should be_true
      subject.matches?(facts) { |name| name == "git" }.should be_false
    end

    it "requires only one of commandExists" do
      condition, _ = parse("commandExists: [paru, yay]")
      subject = condition.not_nil!

      subject.matches?(facts) { |name| name == "yay" }.should be_true
      subject.matches?(facts) { false }.should be_false
    end
  end

  describe "oneOf" do
    it "matches when any branch matches" do
      condition, diagnostics = parse(<<-YAML)
        oneOf:
          - distribution: fedora
          - distribution: arch
        YAML

      diagnostics.empty?.should be_true
      subject = condition.not_nil!
      subject.matches?(facts(Fluxion::Distribution::Fedora)) { true }.should be_true
      subject.matches?(facts(Fluxion::Distribution::Arch)) { true }.should be_true
      subject.matches?(facts(Fluxion::Distribution::Debian)) { true }.should be_false
    end

    it "accepts the architecture spellings the enum documents" do
      # `spec.target.os.architecture` goes through `Architecture.from_config?`,
      # which accepts x86_64 and x64 alongside amd64. A `when:` guard describes
      # the same fact, so it has to accept the same words — otherwise the alias
      # a profile uses in one field silently fails to match in the other.
      %w[amd64 x86_64 x64].each do |spelling|
        condition, diagnostics = parse("architecture: #{spelling}")
        diagnostics.empty?.should be_true
        condition.not_nil!.matches?(
          facts(architecture: Fluxion::Architecture::Amd64)) { true }.should be_true
      end
    end

    it "accepts the os-family spellings the enum documents" do
      %w[fedora rhel redhat].each do |spelling|
        condition, _ = parse("osFamily: #{spelling}")
        condition.not_nil!.matches?(
          facts(family: Fluxion::OsFamily::Fedora)) { true }.should be_true
      end
    end

    it "still refuses a host the alias does not describe" do
      condition, _ = parse("architecture: aarch64")
      condition.not_nil!.matches?(
        facts(architecture: Fluxion::Architecture::Amd64)) { true }.should be_false
      condition.not_nil!.matches?(
        facts(architecture: Fluxion::Architecture::Arm64)) { true }.should be_true
    end

    it "rejects a value outside a closed vocabulary instead of never matching" do
      # `amd46` can match no host, so it is a typo, and a guard that silently
      # excludes every machine is as wrong as one that excludes none.
      condition, diagnostics = parse("architecture: amd46")
      diagnostics.errors.map(&.to_s).join.should contain("when.architecture: can never match: amd46")
      condition.not_nil!.matches?(
        facts(architecture: Fluxion::Architecture::Amd64)) { true }.should be_false
    end

    it "combines a top-level matcher with its branches" do
      # Both have to hold: the architecture gate and one of the distributions.
      condition, _ = parse(<<-YAML)
        architecture: amd64
        oneOf:
          - distribution: fedora
          - distribution: arch
        YAML

      subject = condition.not_nil!
      subject.matches?(facts(Fluxion::Distribution::Fedora,
        architecture: Fluxion::Architecture::Amd64)) { true }.should be_true
      subject.matches?(facts(Fluxion::Distribution::Fedora,
        architecture: Fluxion::Architecture::Arm64)) { true }.should be_false
    end
  end

  describe "version and codename" do
    it "matches a version" do
      condition, _ = parse("version: \"41\"")
      subject = condition.not_nil!

      subject.matches?(facts(version: "41")) { true }.should be_true
      subject.matches?(facts(version: "40")) { true }.should be_false
    end

    it "matches a codename" do
      condition, _ = parse("codename: bookworm")
      subject = condition.not_nil!

      subject.matches?(facts(codename: "bookworm")) { true }.should be_true
      subject.matches?(facts(codename: "trixie")) { true }.should be_false
    end
  end

  describe "failing closed" do
    it "rejects a misspelt matcher instead of dropping it" do
      # `distro: fedora` next to a valid matcher used to leave a condition
      # holding only the valid one, so a Fedora-only step ran everywhere.
      condition, diagnostics = parse("{distro: fedora, architecture: amd64}")

      diagnostics.errors.map(&.to_s).should eq(
        ["error when.distro: unknown field 'distro' (did you mean 'distribution'?)"])
      condition.should_not be_nil
    end

    it "rejects a matcher object that names no value" do
      _, diagnostics = parse("distribution: {anyOf: [fedora]}")
      messages = diagnostics.errors.map(&.to_s)

      messages.should contain("error when.distribution.anyOf: unknown field 'anyOf' (did you mean 'oneOf'?)")
      messages.any?(&.starts_with?("error when.distribution: names no value to match")).should be_true
    end

    it "says once what is wrong with a block whose only matcher is misspelt" do
      _, diagnostics = parse("distributon: fedora")
      diagnostics.errors.size.should eq(1)
    end

    it "explains that os is the distribution family" do
      _, diagnostics = parse("os: linux")
      diagnostics.errors.first.to_s.should contain("every host Fluxion runs on is Linux")
    end

    it "rejects a value outside the gpu, chassis and virtualization vocabularies" do
      %w[gpu chassis virtualization].each do |fact|
        _, diagnostics = parse("#{fact}: nonsense")
        diagnostics.errors.first.to_s.should contain("when.#{fact}: can never match: nonsense")
      end
    end
  end

  describe "host and hardware matchers" do
    it "holds a hostname written with its domain to the short name the host reports" do
      # `tower.lan`, copied from `hostname`, was compared with `tower` and
      # matched on no machine at all.
      condition, diagnostics = parse("hostname: [tower.lan, box]")

      diagnostics.empty?.should be_true
      condition.not_nil!.hostname.not_nil!.values.should eq(%w[tower box])
      condition.not_nil!.matches?(Fluxion::HostFacts.new(hostname: "tower")) { false }.should be_true
    end

    it "parses hostname, gpu, chassis and virtualization" do
      condition, diagnostics = parse(<<-YAML)
        hostname: [thinkpad, framework]
        gpu: amd
        chassis: laptop
        virtualization: {oneOf: [none, vm]}
        YAML

      diagnostics.empty?.should be_true
      condition = condition.not_nil!
      condition.hostname.not_nil!.values.should eq(%w[thinkpad framework])
      condition.gpu.not_nil!.values.should eq(%w[amd])
      condition.chassis.not_nil!.values.should eq(%w[laptop])
      condition.virtualization.not_nil!.values.should eq(%w[none vm])
    end

    it "keeps a derivative's own name instead of folding it into its base" do
      # Folding `cachyos` into `arch` would make it select plain Arch too.
      condition, _ = parse("distribution: [cachyos, archlinux]")
      condition.not_nil!.distribution.not_nil!.values.should eq(%w[cachyos arch])
    end
  end

  describe "env" do
    it "reads a name or a list of names as must-be-set" do
      condition, diagnostics = parse("env: [WAYLAND_DISPLAY, DISPLAY]")

      diagnostics.empty?.should be_true
      condition.not_nil!.environment.should eq({"WAYLAND_DISPLAY" => nil, "DISPLAY" => nil})
    end

    it "reads a mapping as name to expected value" do
      condition, diagnostics = parse("env: {XDG_SESSION_TYPE: [wayland, x11]}")

      diagnostics.empty?.should be_true
      condition.not_nil!.environment["XDG_SESSION_TYPE"].not_nil!.values.should eq(%w[wayland x11])
    end

    it "rejects something that is not a variable name" do
      _, diagnostics = parse("env: [\"NOT A NAME\"]")
      diagnostics.errors.first.to_s.should contain("'NOT A NAME' is not an environment variable name")
    end
  end
end
