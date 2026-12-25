require "file_utils"

# Drives the CLI the way a user does — an argv in, an exit code and two
# streams out — with whatever fakes the example needs.
module CliHelpers
  extend self

  record Invocation, exit_code : Fluxion::CLI::ExitCode, stdout : String, stderr : String do
    def json : JSON::Any
      JSON.parse(stdout)
    end
  end

  def run(arguments : Array(String), deps : Fluxion::CLI::Deps = offline_deps) : Invocation
    output = IO::Memory.new
    errors = IO::Memory.new
    code = Fluxion::CLI::Style.with_color(false) do
      Fluxion::CLI::App.new(Fluxion::CLI::GlobalOptions.new, output, errors, deps).run(arguments)
    end
    Invocation.new(code, output.to_s, errors.to_s)
  end

  # Nothing here reaches the machine running the suite: no process is
  # spawned, no socket opened, and state lives in a directory of its own.
  def offline_deps(runner : Fluxion::Executor::ShellRunner = Fluxion::Executor::FakeShellRunner.new,
                   host : Fluxion::HostFacts = ProfileHelpers.arch_host,
                   store : Fluxion::State::Store? = nil,
                   system_root : String = "/nonexistent",
                   reachable : Bool = true) : Fluxion::CLI::Deps
    Fluxion::CLI::Deps.new(
      runner: runner,
      store: store || Fluxion::State::Store.new(File.tempname("fluxion-cli-state")),
      host_facts: host,
      reachable: ->(_host : String) { reachable },
      system_root: system_root,
    )
  end

  def in_directory(& : String -> T) : T forall T
    directory = File.tempname("fluxion-cli-spec")
    Dir.mkdir_p(directory)
    begin
      yield directory
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  # Sets environment variables for the block and puts back what was there.
  def with_env(values : Hash(String, String?), & : -> T) : T forall T
    saved = values.keys.to_h { |key| {key, ENV[key]?} }
    values.each { |key, value| value ? (ENV[key] = value) : ENV.delete(key) }
    begin
      yield
    ensure
      saved.each { |key, value| value ? (ENV[key] = value) : ENV.delete(key) }
    end
  end
end
