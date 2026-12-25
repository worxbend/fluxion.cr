require "../spec_helper"

private def facts(**options)
  Fluxion::HostFacts.new(**options)
end

private def no_commands
  ->(_command : String) { false }
end

describe Fluxion::Condition do
  fedora = facts(
    distribution: Fluxion::Distribution::Fedora,
    family: Fluxion::OsFamily::Fedora,
    distribution_id: "fedora",
    version: "44",
    architecture: Fluxion::Architecture::Amd64,
  )

  it "selects an entry when nothing is declared" do
    condition = Fluxion::Condition.new
    condition.empty?.should be_true
    condition.matches?(fedora) { false }.should be_true
  end

  it "ORs the values inside one field" do
    condition = Fluxion::Condition.new(distribution: Fluxion::Matcher.new(%w[debian fedora]))
    condition.matches?(fedora) { false }.should be_true
  end

  it "ANDs across fields" do
    condition = Fluxion::Condition.new(
      distribution: Fluxion::Matcher.of("fedora"),
      architecture: Fluxion::Matcher.of("arm64"),
    )
    condition.matches?(fedora) { false }.should be_false
  end

  it "never matches an undetected fact" do
    unknown = facts(distribution: Fluxion::Distribution::Debian)
    condition = Fluxion::Condition.new(codename: Fluxion::Matcher.of("bookworm"))
    condition.matches?(unknown) { false }.should be_false
  end

  it "falls back to the raw os-release id for an unmapped distribution" do
    exotic = facts(distribution_id: "nixos")
    condition = Fluxion::Condition.new(distribution: Fluxion::Matcher.of("nixos"))
    condition.matches?(exotic) { false }.should be_true
  end

  it "requires every command in `commands`" do
    condition = Fluxion::Condition.new(required_commands: %w[git curl])
    condition.matches?(fedora) { |command| command == "git" }.should be_false
    condition.matches?(fedora) { true }.should be_true
  end

  it "requires only one command in `commandExists`" do
    condition = Fluxion::Condition.new(any_commands: %w[apt dnf])
    condition.matches?(fedora) { |command| command == "dnf" }.should be_true
    condition.matches?(fedora) { false }.should be_false
  end

  it "selects when any oneOf branch matches" do
    condition = Fluxion::Condition.new(branches: [
      Fluxion::Condition.new(distribution: Fluxion::Matcher.of("debian")),
      Fluxion::Condition.new(distribution: Fluxion::Matcher.of("fedora")),
    ])
    condition.matches?(fedora) { false }.should be_true
  end

  describe "#unmet_reason" do
    it "is nil exactly when the condition matches" do
      condition = Fluxion::Condition.new(distribution: Fluxion::Matcher.of("fedora"))
      condition.unmet_reason(fedora, &no_commands).should be_nil
    end

    it "names the field, the host value, and the requirement" do
      condition = Fluxion::Condition.new(distribution: Fluxion::Matcher.new(%w[arch debian]))
      reason = condition.unmet_reason(fedora, &no_commands)
      reason.should eq("distribution is fedora, needs one of [arch, debian]")
    end

    it "says which fact was undetected rather than showing a blank" do
      condition = Fluxion::Condition.new(codename: Fluxion::Matcher.of("noble"))
      condition.unmet_reason(fedora, &no_commands).should eq("codename is unknown, needs noble")
    end

    it "names the first missing required command" do
      condition = Fluxion::Condition.new(required_commands: %w[git curl])
      condition.unmet_reason(fedora) { |command| command == "git" }.should eq("curl is not on PATH")
    end

    it "reports the whole set when no optional command is present" do
      condition = Fluxion::Condition.new(any_commands: %w[apt dnf])
      condition.unmet_reason(fedora, &no_commands).should eq("none of [apt, dnf] is on PATH")
    end

    it "reports an exhausted oneOf" do
      condition = Fluxion::Condition.new(branches: [
        Fluxion::Condition.new(distribution: Fluxion::Matcher.of("debian")),
      ])
      condition.unmet_reason(fedora, &no_commands).should eq("no oneOf branch matched")
    end

    it "checks facts in schema order" do
      condition = Fluxion::Condition.new(
        os_family: Fluxion::Matcher.of("debian"),
        distribution: Fluxion::Matcher.of("debian"),
      )
      condition.unmet_reason(fedora, &no_commands).not_nil!.should start_with("os family")
    end
  end
end

describe Fluxion::Matcher do
  it "drops blank entries and normalizes case" do
    matcher = Fluxion::Matcher.new(["  Fedora ", "", "ARCH"])
    matcher.values.should eq(%w[fedora arch])
  end

  it "renders a single value bare and several as a set" do
    Fluxion::Matcher.of("fedora").to_s.should eq("fedora")
    Fluxion::Matcher.new(%w[a b]).to_s.should eq("one of [a, b]")
  end

  describe "distribution" do
    cachyos = facts(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
      distribution_id: "cachyos")
    arch = facts(distribution: Fluxion::Distribution::Arch, family: Fluxion::OsFamily::Arch,
      distribution_id: "arch")

    it "matches a derivative by its own os-release ID" do
      # The ID used to be consulted only for an unmapped distribution, so on
      # CachyOS the compared value was always `arch` and this never matched.
      condition = Fluxion::Condition.new(distribution: Fluxion::Matcher.of("cachyos"))
      condition.matches?(cachyos) { false }.should be_true
      condition.matches?(arch) { false }.should be_false
    end

    it "still matches a derivative by the base it maps to" do
      condition = Fluxion::Condition.new(distribution: Fluxion::Matcher.of("arch"))
      condition.matches?(cachyos) { false }.should be_true
      condition.matches?(arch) { false }.should be_true
    end

    it "names every name the host answers to in the skip reason" do
      condition = Fluxion::Condition.new(distribution: Fluxion::Matcher.of("fedora"))
      condition.unmet_reason(cachyos) { false }.should eq("distribution is cachyos (arch), needs fedora")
      condition.unmet_reason(arch) { false }.should eq("distribution is arch, needs fedora")
      condition.unmet_reason(facts) { false }.should eq("distribution is unknown, needs fedora")
    end
  end

  describe "hardware and host facts" do
    it "matches a gpu vendor when any adapter is from it" do
      hybrid = facts(gpus: %w[intel nvidia])
      Fluxion::Condition.new(gpu: Fluxion::Matcher.of("nvidia")).matches?(hybrid) { false }.should be_true
      Fluxion::Condition.new(gpu: Fluxion::Matcher.of("amd")).unmet_reason(hybrid) { false }
        .should eq("gpu is intel (nvidia), needs amd")
    end

    it "tells a machine with no gpu from one whose gpu is unknown" do
      none = Fluxion::Condition.new(gpu: Fluxion::Matcher.of("none"))
      none.matches?(facts(gpus: [] of String)) { false }.should be_true
      # Undetected is not "none": guessing either way would be wrong on half
      # the machines, so it matches nothing.
      none.matches?(facts) { false }.should be_false
      none.unmet_reason(facts) { false }.should eq("gpu is unknown, needs none")
    end

    it "matches hostname, chassis and virtualization" do
      host = facts(hostname: "ThinkPad", chassis: "laptop", virtualization: "none")
      Fluxion::Condition.new(hostname: Fluxion::Matcher.new(%w[thinkpad framework])).matches?(host) { false }.should be_true
      Fluxion::Condition.new(chassis: Fluxion::Matcher.of("desktop")).matches?(host) { false }.should be_false
      Fluxion::Condition.new(virtualization: Fluxion::Matcher.of("none")).matches?(host) { false }.should be_true
    end
  end

  describe "environment" do
    host = facts(environment: {"XDG_SESSION_TYPE" => "wayland", "EMPTY" => ""})

    it "requires a variable to be set, and non-empty" do
      set = Fluxion::Condition.new(environment: {"XDG_SESSION_TYPE" => nil.as(Fluxion::Matcher?)})
      set.matches?(host) { false }.should be_true

      Fluxion::Condition.new(environment: {"EMPTY" => nil.as(Fluxion::Matcher?)}).unmet_reason(host) { false }
        .should eq("environment variable EMPTY is not set")
      Fluxion::Condition.new(environment: {"NOPE" => nil.as(Fluxion::Matcher?)}).matches?(host) { false }.should be_false
    end

    it "compares the value when one is given" do
      wayland = Fluxion::Condition.new(environment: {"XDG_SESSION_TYPE" => Fluxion::Matcher.of("wayland").as(Fluxion::Matcher?)})
      x11 = Fluxion::Condition.new(environment: {"XDG_SESSION_TYPE" => Fluxion::Matcher.of("x11").as(Fluxion::Matcher?)})

      wayland.matches?(host) { false }.should be_true
      x11.unmet_reason(host) { false }.should eq("environment variable XDG_SESSION_TYPE is 'wayland', needs x11")
    end

    it "reads the facts it is handed, never the process environment" do
      ENV["FLUXION_SPEC_CONDITION_ENV"] = "set"
      begin
        condition = Fluxion::Condition.new(environment: {"FLUXION_SPEC_CONDITION_ENV" => nil.as(Fluxion::Matcher?)})
        condition.matches?(facts) { false }.should be_false
      ensure
        ENV.delete("FLUXION_SPEC_CONDITION_ENV")
      end
    end
  end

  it "knows whether its answer can change while a run is in progress" do
    Fluxion::Condition.new(distribution: Fluxion::Matcher.of("arch")).depends_on_path?.should be_false
    Fluxion::Condition.new(required_commands: ["paru"]).depends_on_path?.should be_true
    Fluxion::Condition.new(branches: [Fluxion::Condition.new(any_commands: ["yay"])]).depends_on_path?.should be_true
  end
end
