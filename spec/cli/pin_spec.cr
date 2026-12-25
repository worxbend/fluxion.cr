require "../spec_helper"

private URL   = "https://example.test/install.sh"
private ZEROS = "0" * 64

private def profile(digest : String) : String
  ProfileHelpers.manifest(<<-STEPS, "arch")
    # the installer I reviewed in March
    - name: tool
      kind: toolchain
      spec:
        kind: GENERIC
        installScriptUrl: #{URL}
        sha256: "#{digest}"
    STEPS
end

private record PinRun, exit_code : Fluxion::CLI::ExitCode, stdout : String, stderr : String, file : String

# Runs `fluxion pin` with `served` behind the URL, against a profile on disk.
private def pin(arguments : Array(String), served : String, yaml : String? = nil) : PinRun
  output = IO::Memory.new
  errors = IO::Memory.new
  command = Fluxion::CLI::PinCommand.new(Fluxion::CLI::GlobalOptions.new, output, errors,
    Fluxion::CLI::Deps.new(runner: Fluxion::Executor::FakeShellRunner.new))
  command.transport = Fluxion::Executor::FakeHttpTransport.new.on(URL, served)

  run = ->(args : Array(String), path : String?) do
    code = Fluxion::CLI::Style.with_color(false) { command.run(args) }
    PinRun.new(code, output.to_s, errors.to_s, path ? File.read(path) : "")
  end
  return run.call(arguments, nil) unless yaml

  ProfileHelpers.with_profile(yaml) { |path| run.call(arguments + ["-c", path], path) }
end

describe Fluxion::CLI::PinCommand do
  it "prints the digest of a URL, ready to paste into a new step" do
    result = pin([URL], "installer v1")

    result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
    result.stdout.should contain("sha256: #{Digest::SHA256.hexdigest("installer v1")}")
  end

  it "reports a changed installer with both digests and exits non-zero" do
    pinned = Digest::SHA256.hexdigest("installer v1")
    result = pin([] of String, "installer v2", profile(pinned))

    result.exit_code.should eq(Fluxion::CLI::PinCommand::OUT_OF_DATE)
    result.stdout.should contain("pinned sha256: #{pinned}")
    result.stdout.should contain("served sha256: #{Digest::SHA256.hexdigest("installer v2")}")
    result.stdout.should contain("--write")
    # Reporting is not re-pinning.
    result.file.should contain(pinned)
  end

  it "exits zero when every pin is current" do
    result = pin([] of String, "installer v1", profile(Digest::SHA256.hexdigest("installer v1")))

    result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
    result.stdout.should contain("current")
  end

  it "rewrites the digest in place with --write and keeps the rest of the file" do
    result = pin(["--write"], "installer v2", profile(ZEROS))

    result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
    # Quoted, as a placeholder of zeros has to be: bare, YAML reads it as the
    # number 0.
    result.file.should contain(%(sha256: "#{Digest::SHA256.hexdigest("installer v2")}"))
    result.file.should_not contain(ZEROS)
    result.file.should contain("# the installer I reviewed in March")
  end
end
