require "../spec_helper"

describe Fluxion::CLI::KindReference do
  # The reference is compiled in from docs/config-schema.md. A kind added to
  # the table without a section there would ship with no field help, and this
  # is what says so.
  Fluxion::Config::PlanKinds::ALL.each do |kind|
    it "has a section with an example for #{kind.id}" do
      reference = Fluxion::CLI::KindReference.for(kind.id).should_not be_nil
      reference.should contain("`#{kind.id}`")
      reference.should contain("```yaml")
      reference.should contain("kind: #{kind.id}")
    end
  end

  it "stops at the next section rather than running on" do
    reference = Fluxion::CLI::KindReference.for("aur-packages").not_nil!
    reference.should contain("packageManager: paru")
    reference.should_not contain("### `cargo-packages`")
  end

  it "is not fooled by a # inside a fenced example" do
    reference = Fluxion::CLI::KindReference.for("pacman-repository").not_nil!
    reference.should contain("sigLevel")
    reference.should contain("# default: the step name")
  end

  it "explains the parts of a profile that are not kinds" do
    Fluxion::CLI::KindReference.for("step").not_nil!.should contain("continueOnError")
    Fluxion::CLI::KindReference.for("when").not_nil!.should start_with("### Conditions")
    Fluxion::CLI::KindReference::TOPICS.each_key do |topic|
      Fluxion::CLI::KindReference.for(topic).should_not be_nil
    end
  end

  it "knows nothing about a kind that does not exist" do
    Fluxion::CLI::KindReference.for("pacman-package").should be_nil
  end
end

describe "fluxion kinds KIND and fluxion explain KIND" do
  it "prints the fields and an example without needing a profile" do
    %w[kinds explain].each do |command|
      result = CliHelpers.run([command, "pacman-packages"])
      result.exit_code.success?.should be_true
      result.stdout.should contain("kind: pacman-packages")
      result.stdout.should contain("packages:")
      result.stderr.should be_empty
    end
  end

  it "accepts --describe as the flag spelling" do
    CliHelpers.run(["kinds", "--describe", "file-writes"]).stdout.should contain("destination:")
  end

  it "suggests the kind a typo was meant to be" do
    result = CliHelpers.run(["kinds", "pacman-package"])
    result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    result.stderr.should contain("Unknown kind 'pacman-package'. Did you mean 'pacman-packages'?")

    explained = CliHelpers.run(["explain", "sistemd-unit"])
    explained.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    explained.stderr.should contain("Did you mean 'systemd-unit'?")
  end

  it "carries the reference in the JSON form" do
    result = CliHelpers.run(["kinds", "aur-packages", "--format", "json"])
    result.json["id"].should eq("aur-packages")
    result.json["reference"].as_s.should contain("packageManager")
  end

  it "asks for exactly one thing to explain" do
    result = CliHelpers.run(["explain"])
    result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    result.stderr.should contain("fluxion explain pacman-packages")
  end
end
