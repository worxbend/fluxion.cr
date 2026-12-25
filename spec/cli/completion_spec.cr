require "../spec_helper"

private def tree : Fluxion::CLI::Completion::Node
  globals = Fluxion::CLI::GlobalOptions.new
  Fluxion::CLI::Completion.tree(Fluxion::CLI::App.new(globals, IO::Memory.new, IO::Memory.new).commands, globals)
end

private def node(*path : String) : Fluxion::CLI::Completion::Node
  path.reduce(tree) { |current, name| current.children.find!(&.name.== name) }
end

describe Fluxion::CLI::Completion do
  it "reads each command's flags out of the parser that accepts them" do
    flags = node("apply").flags
    dry_run = flags.find!(&.long.== "dry-run")
    dry_run.takes_value?.should be_false

    yes = flags.find!(&.long.== "yes")
    yes.short.should eq("y")

    config = flags.find!(&.long.== "config")
    config.short.should eq("c")
    config.value.should eq("PATH")
    config.path?.should be_true
  end

  it "takes a flag's choices from its own help text" do
    node("plan").flags.find!(&.long.== "format").choices.should eq(%w[text table tree json])
    node("status").flags.find!(&.long.== "summary").choices.should be_empty
  end

  it "walks into subcommands" do
    node("state").children.map(&.name).should contain("forget")
    node("state", "forget").flags.map(&.long).should contain("item")
    node("import").children.map(&.name).should eq(%w[all packages flatpaks])
  end

  it "lists every command the binary has, itself included" do
    names = tree.children.map(&.name)
    names.should eq(Fluxion::CLI::App.new.commands.map(&.name))
    names.should contain("completion")
  end

  it "offers kind names where a kind is expected" do
    node("kinds").arguments.should eq(Fluxion::Config::PlanKinds.ids)
    node("explain").arguments.should contain("pacman-packages")
  end
end

describe "fluxion completion" do
  %w[bash zsh fish].each do |shell|
    it "prints a #{shell} script naming every command and a flag of each" do
      result = CliHelpers.run(["completion", shell])
      result.exit_code.success?.should be_true
      Fluxion::CLI::App.new.commands.each { |command| result.stdout.should contain(command.name) }
      result.stdout.should contain("exit-code")
      result.stdout.should contain("skip-already-installed")
    end
  end

  it "starts the zsh script with the tag compinit looks for" do
    CliHelpers.run(["completion", "zsh"]).stdout.should start_with("#compdef fluxion\n")
  end

  it "asks which shell when it cannot tell" do
    CliHelpers.with_env({"SHELL" => "/bin/tcsh"} of String => String?) do
      result = CliHelpers.run(["completion"])
      result.exit_code.should eq(Fluxion::CLI::ExitCode::InvalidInput)
      result.stderr.should contain("fluxion completion bash|zsh|fish")
    end
  end

  it "defaults to the login shell" do
    CliHelpers.with_env({"SHELL" => "/usr/bin/zsh"} of String => String?) do
      CliHelpers.run(["completion"]).stdout.should start_with("#compdef fluxion")
    end
  end
end
