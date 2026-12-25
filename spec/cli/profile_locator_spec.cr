require "../spec_helper"

private PROFILE = ProfileHelpers.manifest(<<-YAML, distribution: "arch")
  - name: tools
    kind: pacman-packages
    spec:
      packages: [tree]
  YAML

# Every example runs with the three ambient inputs pinned — the variable, the
# XDG config home and the working directory — so none of them leaks in from
# wherever the suite happens to run.
private def isolated(env : Hash(String, String?) = {} of String => String?, & : String -> T) : T forall T
  CliHelpers.in_directory do |directory|
    defaults = {"FLUXION_CONFIG" => nil, "XDG_CONFIG_HOME" => File.join(directory, "xdg")} of String => String?
    CliHelpers.with_env(defaults.merge(env)) { yield directory }
  end
end

describe Fluxion::CLI::ProfileLocator do
  it "uses the path -c names without looking anywhere else" do
    isolated do |directory|
      File.write(File.join(directory, "fluxion.yaml"), PROFILE)
      location = Fluxion::CLI::ProfileLocator.locate("elsewhere.yaml", directory)

      location.path.should eq("elsewhere.yaml")
      location.source.flag?.should be_true
    end
  end

  it "prefers FLUXION_CONFIG to a profile in the working directory" do
    isolated do |directory|
      named = File.join(directory, "named.yaml")
      File.write(named, PROFILE)
      File.write(File.join(directory, "fluxion.yaml"), PROFILE)

      CliHelpers.with_env({"FLUXION_CONFIG" => named} of String => String?) do
        location = Fluxion::CLI::ProfileLocator.locate(nil, directory)
        location.path.should eq(named)
        location.source.environment?.should be_true
      end
    end
  end

  it "refuses a FLUXION_CONFIG that names no file rather than falling through" do
    # Falling through would apply a different profile from the configured one.
    isolated do |directory|
      File.write(File.join(directory, "fluxion.yaml"), PROFILE)
      CliHelpers.with_env({"FLUXION_CONFIG" => File.join(directory, "gone.yaml")} of String => String?) do
        error = expect_raises(Fluxion::CLI::Failure, /FLUXION_CONFIG names .*gone\.yaml, which does not exist/) do
          Fluxion::CLI::ProfileLocator.locate(nil, directory)
        end
        error.exit_code.should eq(Fluxion::CLI::ExitCode::ConfigurationError)
      end
    end
  end

  it "finds fluxion.yaml in the working directory before the default profile" do
    isolated do |directory|
      Dir.mkdir_p(File.join(directory, "xdg", "fluxion"))
      File.write(File.join(directory, "xdg", "fluxion", "default.yaml"), PROFILE)
      File.write(File.join(directory, "fluxion.yaml"), PROFILE)

      location = Fluxion::CLI::ProfileLocator.locate(nil, directory)
      location.path.should eq(File.join(directory, "fluxion.yaml"))
      location.source.working_directory?.should be_true
    end
  end

  it "falls back to the default profile under XDG_CONFIG_HOME" do
    isolated do |directory|
      Dir.mkdir_p(File.join(directory, "xdg", "fluxion"))
      default = File.join(directory, "xdg", "fluxion", "default.yaml")
      File.write(default, PROFILE)

      location = Fluxion::CLI::ProfileLocator.locate(nil, directory)
      location.path.should eq(default)
      location.source.default?.should be_true
    end
  end

  it "lists everywhere it looked, and how to make a profile, when there is none" do
    isolated do |directory|
      error = expect_raises(Fluxion::CLI::Failure, /No profile found/) do
        Fluxion::CLI::ProfileLocator.locate(nil, directory)
      end
      message = error.message.to_s
      message.should contain("$FLUXION_CONFIG")
      message.should contain("./fluxion.yaml")
      message.should contain(File.join(directory, "xdg", "fluxion", "default.yaml"))
      message.should contain("fluxion generate")
      error.exit_code.should eq(Fluxion::CLI::ExitCode::ConfigurationError)
    end
  end
end

describe "profile discovery from the command line" do
  it "says on stderr which profile it picked up, keeping stdout for the answer" do
    isolated do |directory|
      path = File.join(directory, "named.yaml")
      File.write(path, PROFILE)
      CliHelpers.with_env({"FLUXION_CONFIG" => path} of String => String?) do
        result = CliHelpers.run(["list", "--format", "json"])

        result.exit_code.success?.should be_true
        result.stderr.should contain("Using profile #{path} (FLUXION_CONFIG)")
        result.json["profileName"].should eq("test")
      end
    end
  end

  it "says nothing when the profile was named with -c" do
    isolated do |directory|
      path = File.join(directory, "named.yaml")
      File.write(path, PROFILE)
      CliHelpers.run(["list", "-c", path]).stderr.should be_empty
    end
  end
end

describe "Fluxion::CLI::App.hoist_command" do
  it "moves global flags written before the command to after it" do
    Fluxion::CLI::App.hoist_command(%w[-c x.yaml --no-tui apply --yes])
      .should eq(%w[apply --yes -c x.yaml --no-tui])
  end

  it "keeps the value of --config=FILE attached" do
    Fluxion::CLI::App.hoist_command(%w[--config=x.yaml plan]).should eq(%w[plan --config=x.yaml])
  end

  it "does not mistake the value of -c for the command" do
    Fluxion::CLI::App.hoist_command(%w[-c apply status]).should eq(%w[status -c apply])
  end

  it "leaves a line that already starts with the command alone" do
    Fluxion::CLI::App.hoist_command(%w[apply -c x.yaml]).should eq(%w[apply -c x.yaml])
  end

  it "leaves --help and --version before a command for fluxion itself" do
    Fluxion::CLI::App.hoist_command(%w[--help apply]).should eq(%w[--help apply])
    Fluxion::CLI::App.hoist_command(%w[-V]).should eq(%w[-V])
  end

  it "runs a command whose global flags came first" do
    ProfileHelpers.with_profile(PROFILE) do |path|
      result = CliHelpers.run(["--no-color", "-c", path, "list", "--format", "json"])
      result.exit_code.success?.should be_true
      result.json["profileName"].should eq("test")
    end
  end

  it "suggests the command a typo was probably meant to be" do
    result = CliHelpers.run(["staus"])
    result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    result.stderr.should contain("Unknown command 'staus'")
    result.stderr.should contain("Did you mean 'status'?")
  end

  it "names the command and its help when an option is unknown" do
    result = CliHelpers.run(["plan", "--show-commands"])
    result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
    result.stderr.should contain("Unknown option '--show-commands' for 'fluxion plan'")
    result.stderr.should contain("fluxion plan --help")
  end
end
