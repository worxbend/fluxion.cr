require "../spec_helper"

# `RunEnvironment` changes the process environment on purpose, so every
# example runs against a scratch HOME and puts back what it touched.
private def with_home(& : String ->) : Nil
  home = File.tempname("fluxion-home")
  Dir.mkdir_p(home)
  saved = {"HOME", "PATH", "CARGO_HOME", "GOPATH", "GOBIN", "SDKMAN_DIR", "PNPM_HOME", "PYENV_ROOT"}
    .to_h { |name| {name, ENV[name]?} }
  begin
    saved.each_key { |name| ENV.delete(name) unless name == "PATH" }
    ENV["HOME"] = home
    ENV["PATH"] = "/usr/bin:/bin"
    Fluxion::Executor::RunEnvironment.reset
    yield home
  ensure
    saved.each { |name, value| value ? (ENV[name] = value) : ENV.delete(name) }
    Fluxion::Executor::RunEnvironment.reset
    FileUtils.rm_rf(home)
  end
end

private def path_entries : Array(String)
  ENV["PATH"].split(':')
end

private def executable(path : String) : Nil
  Dir.mkdir_p(File.dirname(path))
  File.write(path, "#!/bin/sh\n")
  File.chmod(path, 0o755)
end

describe Fluxion::Executor::RunEnvironment do
  it "puts ~/.cargo/bin on PATH once rustup has created it" do
    with_home do |home|
      Fluxion::Executor::RunEnvironment.refresh
      path_entries.should_not contain(File.join(home, ".cargo", "bin"))
      Fluxion::Host.resolve_command("cargo").should be_nil

      # What the rustup installer does, mid-run.
      executable(File.join(home, ".cargo", "bin", "cargo"))
      Fluxion::Executor::RunEnvironment.refresh

      path_entries.first.should eq(File.join(home, ".cargo", "bin"))
      Fluxion::Host.resolve_command("cargo").should eq(File.join(home, ".cargo", "bin", "cargo"))
    end
  end

  it "has ~/.local/bin on PATH before anything has created it" do
    # dotenvx's installer, told to install there, first checks that the
    # directory is on PATH and only then creates it.
    with_home do |home|
      Fluxion::Executor::RunEnvironment.refresh

      Dir.exists?(File.join(home, ".local", "bin")).should be_false
      path_entries.should contain(File.join(home, ".local", "bin"))
      # No other directory is promised ahead of time.
      path_entries.should eq([File.join(home, ".local", "bin"), "/usr/bin", "/bin"])
    end
  end

  it "follows CARGO_HOME and GOPATH rather than assuming the defaults" do
    with_home do |home|
      ENV["CARGO_HOME"] = File.join(home, "rust")
      ENV["GOPATH"] = File.join(home, "gopath")
      Dir.mkdir_p(File.join(home, "rust", "bin"))
      Dir.mkdir_p(File.join(home, "gopath", "bin"))

      Fluxion::Executor::RunEnvironment.refresh

      path_entries.should contain(File.join(home, "rust", "bin"))
      path_entries.should contain(File.join(home, "gopath", "bin"))
    end
  end

  it "adds every SDKMAN candidate's current bin directory" do
    with_home do |home|
      maven = File.join(home, ".sdkman", "candidates", "maven", "current", "bin")
      Dir.mkdir_p(maven)

      Fluxion::Executor::RunEnvironment.refresh

      path_entries.should contain(maven)
    end
  end

  it "leaves a directory the user already has on PATH where they put it" do
    with_home do |home|
      local = File.join(home, ".local", "bin")
      Dir.mkdir_p(local)
      ENV["PATH"] = "/usr/bin:#{local}:/bin"

      Fluxion::Executor::RunEnvironment.refresh

      path_entries.should eq(["/usr/bin", local, "/bin"])
    end
  end

  it "does not add a directory twice however often it is refreshed" do
    with_home do |home|
      Dir.mkdir_p(File.join(home, ".local", "bin"))
      3.times { Fluxion::Executor::RunEnvironment.refresh }
      path_entries.count(File.join(home, ".local", "bin")).should eq(1)
    end
  end

  describe "declared exports" do
    it "sets variables at once and adds a directory when it comes to exist" do
      with_home do |home|
        go = File.join(home, ".go", "bin")
        Fluxion::Executor::RunEnvironment.declare(Fluxion::StepExports.new(
          path: [go], variables: {"FLUXION_SPEC_GOROOT" => File.join(home, ".go")}))
        Fluxion::Executor::RunEnvironment.refresh

        ENV["FLUXION_SPEC_GOROOT"].should eq(File.join(home, ".go"))
        path_entries.should_not contain(go)

        Dir.mkdir_p(go)
        Fluxion::Executor::RunEnvironment.refresh
        path_entries.first.should eq(go)
      ensure
        ENV.delete("FLUXION_SPEC_GOROOT")
      end
    end

    it "collects them from every exporting step of a profile" do
      with_home do |home|
        tool = File.join(home, "sdk", "bin")
        Dir.mkdir_p(tool)
        step = Fluxion::ShellCommandStep.new("install",
          [Fluxion::ShellCommandItem.shell("true")],
          exports: Fluxion::StepExports.new(path: [tool]))
        profile = Fluxion::Profile.new("p", Fluxion::TargetOs.new(Fluxion::Distribution::Arch),
          [Fluxion::Phase.new("base", [step] of Fluxion::Step)])

        Fluxion::Executor::RunEnvironment.declare(profile)

        path_entries.should contain(tool)
      end
    end

    it "sources a declared file once it exists and exports what it sets" do
      with_home do |home|
        file = File.join(home, "tool-env.sh")
        Fluxion::Executor::RunEnvironment.declare(Fluxion::StepExports.new(files: [file]))
        Fluxion::Executor::RunEnvironment.refresh
        ENV["FLUXION_SPEC_SOURCED"]?.should be_nil

        # Assigned without `export`, the way nvm.sh and friends do it.
        File.write(file, "FLUXION_SPEC_SOURCED=\"two words\"\nexport PATH=\"#{home}/sourced/bin:$PATH\"\n")
        Fluxion::Executor::RunEnvironment.refresh

        ENV["FLUXION_SPEC_SOURCED"].should eq("two words")
        path_entries.first.should eq(File.join(home, "sourced", "bin"))
      ensure
        ENV.delete("FLUXION_SPEC_SOURCED")
      end
    end

    # Sourcing a file runs it, and loading a profile — all `validate` does —
    # must run nothing.
    it "registers a profile's files without running them when told not to source" do
      with_home do |home|
        file = File.join(home, "tool-env.sh")
        File.write(file, "FLUXION_SPEC_SOURCED=yes\nFLUXION_SPEC_ARGUMENTS=$#\n")
        step = Fluxion::ShellCommandStep.new("install",
          [Fluxion::ShellCommandItem.shell("true")],
          exports: Fluxion::StepExports.new(files: [file]))
        profile = Fluxion::Profile.new("p", Fluxion::TargetOs.new(Fluxion::Distribution::Arch),
          [Fluxion::Phase.new("base", [step] of Fluxion::Step)])

        Fluxion::Executor::RunEnvironment.declare(profile, sourcing: false)
        ENV["FLUXION_SPEC_SOURCED"]?.should be_nil

        # The first thing that asks the host does.
        Fluxion::Executor::RunEnvironment.refresh
        ENV["FLUXION_SPEC_SOURCED"]?.should eq("yes")
        # And the file is sourced with no arguments of its own, not with its
        # own path in $1.
        ENV["FLUXION_SPEC_ARGUMENTS"]?.should eq("0")
      ensure
        ENV.delete("FLUXION_SPEC_SOURCED")
        ENV.delete("FLUXION_SPEC_ARGUMENTS")
      end
    end

    # `nvm install` changes nothing about nvm.sh: what it changes is the
    # default alias beside it.
    it "sources nvm.sh again when nvm's default version changes" do
      with_home do |home|
        root = File.join(home, ".nvm")
        Dir.mkdir_p(root)
        file = File.join(root, "nvm.sh")
        File.write(file, "FLUXION_SPEC_NODE=$(cat \"#{root}/alias/default\" 2>/dev/null || echo none)\n")
        Fluxion::Executor::RunEnvironment.declare(Fluxion::StepExports.new(files: [file]))
        Fluxion::Executor::RunEnvironment.refresh
        ENV["FLUXION_SPEC_NODE"]?.should eq("none")

        Dir.mkdir_p(File.join(root, "alias"))
        File.write(File.join(root, "alias", "default"), "v22")
        Fluxion::Executor::RunEnvironment.refresh

        ENV["FLUXION_SPEC_NODE"]?.should eq("v22")
      ensure
        ENV.delete("FLUXION_SPEC_NODE")
      end
    end

    it "ignores a file that fails instead of failing the run" do
      with_home do |home|
        file = File.join(home, "broken.sh")
        File.write(file, "FLUXION_SPEC_BROKEN=1\nreturn 3\n")
        Fluxion::Executor::RunEnvironment.declare(Fluxion::StepExports.new(files: [file]))

        Fluxion::Executor::RunEnvironment.refresh

        ENV["FLUXION_SPEC_BROKEN"]?.should be_nil
      end
    end
  end

  it "reaches a child process through the real runner" do
    with_home do |home|
      runner = Fluxion::Executor::SystemShellRunner.new(nil)
      runner.command_exists?("fluxion-spec-tool").should be_false

      # An installer step ran; the next command needs what it installed.
      executable(File.join(home, ".local", "bin", "fluxion-spec-tool"))

      runner.command_exists?("fluxion-spec-tool").should be_true
      result = runner.run(Fluxion::Executor::Command.new(["/bin/sh", "-c", "command -v fluxion-spec-tool"]))
      result.stdout.strip.should eq(File.join(home, ".local", "bin", "fluxion-spec-tool"))
    end
  end
end
