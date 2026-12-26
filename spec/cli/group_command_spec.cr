require "../spec_helper"

# A group command hands everything but the verb to the subcommand. These
# drive the CLI as a user would, because the mistakes were all in what the
# user was told to type next.
describe Fluxion::CLI::GroupCommand do
  it "answers --help beside a verb with that subcommand's own flags" do
    # It printed the list of subcommands, so the flags of `state forget`
    # could not be found from the terminal at all.
    result = CliHelpers.run(["state", "forget", "--help"])

    result.exit_code.success?.should be_true
    result.stdout.should contain("Usage: fluxion state forget")
    result.stdout.should contain("--item=KEY")
    result.stdout.should_not contain("Subcommands:")
  end

  it "still lists the subcommands for --help with no verb" do
    result = CliHelpers.run(["state", "--help"])

    result.exit_code.success?.should be_true
    result.stdout.should contain("Subcommands:")
    result.stdout.should contain("forget")
  end

  it "names the whole command when an option is unknown" do
    # 'fluxion show --help' is not a command.
    result = CliHelpers.run(["state", "show", "--bogus"])

    result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    result.stderr.should contain("Unknown option '--bogus' for 'fluxion state show'. Run 'fluxion state show --help'")
  end

  it "does not take the value of -c for the verb" do
    profile = ProfileHelpers.manifest("- name: a\n  kind: commands\n  spec:\n    commands: [\"true\"]", distribution: "arch")
    ProfileHelpers.with_profile(profile) do |path|
      result = CliHelpers.run(["state", "-c", path, "path"])

      result.exit_code.success?.should be_true
      result.stdout.should contain("test.state.json")
    end
  end

  it "takes --profile on every state subcommand, and refuses two different names" do
    CliHelpers.run(["state", "path", "--profile", "work"]).stdout.should contain("work.state.json")
    CliHelpers.run(["state", "show", "--profile", "work"]).stdout.should contain("No state recorded for profile: work")
    CliHelpers.run(["state", "reset", "--profile", "work"]).stdout.should contain("No state recorded for profile: work")

    clash = CliHelpers.run(["state", "show", "home", "--profile", "work"])
    clash.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    clash.stderr.should contain("Two profiles given: 'home' and --profile=work")
  end
end
