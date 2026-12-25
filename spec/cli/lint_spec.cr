require "../spec_helper"

describe Fluxion::CLI::LintCommand do
  it "says what a command step without a probe does now, as advice" do
    # "reruns every time" was true before apply became convergent; told that,
    # and docked ten points a step, a user was sent to fix what is not broken.
    profile = ProfileHelpers.manifest("- name: once\n  kind: commands\n  spec:\n    commands: [\"echo hi\"]", distribution: "arch")

    ProfileHelpers.with_profile(profile) do |path|
      result = CliHelpers.run(["lint", "-c", path, "--format", "json"])
      finding = result.json["findings"].as_a.find! { |found| found["rule"].as_s == "no-probe" }

      finding["severity"].as_s.should eq("info")
      finding["message"].as_s.should contain("runs once and is then trusted from state")
      finding["message"].as_s.should_not contain("reruns every time")
      result.json["score"].as_i.should eq(97)
    end
  end
end
