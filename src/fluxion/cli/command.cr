require "option_parser"

module Fluxion::CLI
  # Options every command understands.
  class GlobalOptions
    # Every `-c` given, in order. Each is a file or a directory; together
    # they make one profile.
    property config_paths : Array(String) = [] of String
    property? no_tui : Bool = false
    property? verbose : Bool = false

    # Set once the discovered profile path has been printed, so a command that
    # loads the profile twice says so once.
    property? profile_announced : Bool = false

    # Colour override. Nil leaves the automatic terminal detection alone.
    property color : Bool? = nil

    # Which profile this invocation uses and why; see `ProfileLocator`. Asked
    # once, so the answer cannot change between two reads in one command.
    # With several `-c` it is the first: the base the others are laid over.
    def profile_location : ProfileLocation
      @profile_location ||= ProfileLocator.locate(@config_paths.first?)
    end

    @profile_location : ProfileLocation?

    # Every path the profile is composed from: what `-c` named, or the one
    # profile that was found when it named nothing.
    def resolved_config_paths : Array(String)
      @config_paths.empty? ? [profile_location.path] : @config_paths
    end

    # The base profile, for output that names a single path.
    def resolved_config_path : String
      profile_location.path
    end

    def explicit_config? : Bool
      !@config_paths.empty?
    end

    # The TUI needs a real terminal. In CI, a pipe, or a build tool this is
    # false regardless of `--no-tui`, so a run never blocks on a UI nobody can
    # see.
    def use_tui? : Bool
      !@no_tui && STDOUT.tty? && STDIN.tty?
    end

    def register(parser : OptionParser) : Nil
      parser.on("-c PATH", "--config=PATH",
        "Profile file or directory; repeat to add overlays " \
        "[default: $FLUXION_CONFIG, ./fluxion.yaml, ~/.config/fluxion/default.yaml]") do |value|
        @config_paths << value
        @profile_location = nil
      end
      parser.on("--no-tui", "Use plain stdout instead of the terminal UI") { @no_tui = true }
      parser.on("-v", "--verbose", "More detailed output") { @verbose = true }
      parser.on("--color", "Force coloured output") { @color = true }
      parser.on("--no-color", "Disable coloured output") { @color = false }
    end

    def apply_color! : Nil
      Style.enabled = @color
    end
  end

  # How structured output should be rendered.
  enum Format
    Text
    Table
    Tree
    Json
    Ndjson
    Mermaid
    Dot
    Markdown
    Html

    def self.from_config?(value : String?) : self?
      return unless value
      parse?(value.strip.downcase)
    end

    def config_name : String
      to_s.downcase
    end
  end

  # One subcommand.
  #
  # Each owns its own option parsing so `fluxion plan --help` describes plan
  # rather than a merged surface, and so adding a command touches one file.
  abstract class Command
    getter globals : GlobalOptions

    # Injectable so specs can assert on what a command renders without
    # spawning the binary, and so a future TUI can capture the same output.
    property output : IO
    property error_output : IO

    # Everything that reaches the outside world, for the same reason as above:
    # a command that builds its own `SystemShellRunner` cannot be handed a fake.
    property deps : Deps

    def initialize(@globals : GlobalOptions = GlobalOptions.new,
                   @output : IO = STDOUT,
                   @error_output : IO = STDERR,
                   @deps : Deps = Deps.new)
    end

    # The words after `fluxion` that reach this command: its name, or for a
    # subcommand the group's name and its own (`state show`). Messages that
    # tell the user what to type use this — `fluxion show --help` is not a
    # command.
    setter invoked_as : String?

    def invoked_as : String
      @invoked_as || name
    end

    # Shorthands so renderers read the same as they would with Kernel#puts.
    protected def puts(*values) : Nil
      if values.empty?
        @output.puts
      else
        values.each { |value| @output.puts(value) }
      end
    end

    protected def print(value) : Nil
      @output.print(value)
    end

    abstract def name : String
    abstract def summary : String
    abstract def run(arguments : Array(String)) : ExitCode

    # Subcommands beneath this one, for `state`, `tools`, `import`, `report`.
    def subcommands : Array(Command)
      [] of Command
    end

    def usage : String
      "fluxion #{name} [options]"
    end

    # The words this command's first positional argument may be, for shell
    # completion. Empty when it takes none, or anything.
    def positional_choices : Array(String)
      [] of String
    end

    # Command-specific flags. The base registers nothing.
    def register(parser : OptionParser) : Nil
    end

    # Parses `arguments`, returning the leftover positional ones.
    protected def parse(arguments : Array(String)) : Array(String)
      positional = [] of String
      parser = option_parser
      parser.unknown_args { |before, after| positional = before + after }
      parser.parse(arguments.dup)
      @globals.apply_color!
      positional
    end

    # The parser for this command's flags and the global ones.
    #
    # Public because `completion` reads the flags back out of it: the shell
    # completions are generated from the parsers that accept the flags, so the
    # two cannot drift apart.
    def option_parser : OptionParser
      OptionParser.new do |options|
        options.banner = "Usage: #{usage}\n\n#{summary}\n"
        register(options)
        @globals.register(options)
        options.on("-h", "--help", "Print this help") do
          @output.puts options
          raise HelpRequested.new
        end
        options.invalid_option do |flag|
          raise Failure.invalid_input(
            "Unknown option '#{flag}' for 'fluxion #{invoked_as}'. " \
            "Run 'fluxion #{invoked_as} --help' to see what it accepts.")
        end
        options.missing_option { |flag| raise Failure.invalid_input("Option '#{flag}' needs a value") }
      end
    end

    # Loads the profile, turning validation failures into a configuration exit.
    protected def load_profile : Profile
      profile = Config::Loader.load(announced_config_paths, deps.host_facts)
      # Here as well as in the orchestrator, so the probes `status` and `diff`
      # run see the directories the profile's steps export, as `apply` does.
      # Without sourcing: loading a profile runs nothing. The files it names
      # are sourced when a command first asks the host something.
      Executor::RunEnvironment.declare(profile, sourcing: false)
      profile
    rescue error : ValidationError
      raise Failure.configuration(error.message || "Config validation failed")
    end

    # The name this profile's state is kept under: `--profile` when given,
    # otherwise the profile's own `metadata.name`.
    #
    # It used to be the literal "default" for every profile, so two profiles
    # applied on one machine wrote the same file — each saw the other's items
    # as "no longer declared", and a one-off command in one could be skipped
    # on the strength of a same-named one in the other.
    protected def state_name(explicit : String?, profile : Profile) : String
      explicit || State::Store.name_for(profile.name)
    end

    # The probes a report is built from, allowed to look as root only where
    # that costs nobody a password.
    #
    # A report never asks for one. What only root can see — a file-writes
    # destination only root may read — it looks at through `sudo -n` when
    # sudo would run a command right now without asking (a NOPASSWD rule, a
    # credential still cached), and otherwise answers from state. Whether
    # sudo would is found out with one `sudo -n true`, and only if a probe
    # needs to know.
    protected def report_probes : Executor::ProbeRegistry
      probes = Executor::ProbeRegistry.for_reports
      probes.privilege = -> { passwordless_sudo? }
      probes
    end

    protected def passwordless_sudo? : Bool
      sudo = deps.sudo
      Host.root? || (sudo.installed? && sudo.ready?)
    end

    # The same, for the commands that work on a state file and need no
    # profile to do it (`state`, `report`): they follow `-c` when it loads,
    # so `fluxion state show` shows what `fluxion apply` just wrote.
    protected def state_name(explicit : String?) : String
      explicit || State::Store.name_for(load_profile.name)
    rescue Error | File::Error
      State::Store::DEFAULT_NAME
    end

    # Loads without failing on diagnostics, for the commands that report them.
    protected def load_with_diagnostics : {Profile, Array(Diagnostic)}
      Config::Loader.load_with_diagnostics(announced_config_paths, deps.host_facts)
    end

    # The profile paths, having said on stderr where the profile came from
    # when the user did not name it. A profile picked up from the working
    # directory or the environment must never be a surprise, and stderr keeps
    # `--format json` on stdout parseable.
    protected def announced_config_paths : Array(String)
      location = @globals.profile_location
      unless location.source.flag? || @globals.profile_announced?
        @globals.profile_announced = true
        @error_output.puts Style.dim("Using profile #{location.path} (#{location.source.label})")
      end
      @globals.resolved_config_paths
    end

    protected def format_option(parser : OptionParser, accepted : Array(Format), &block : Format ->) : Nil
      names = accepted.map(&.config_name)
      parser.on("--format=FORMAT", "Output format: #{names.join(", ")}") do |value|
        format = Format.from_config?(value)
        unless format && accepted.includes?(format)
          raise Failure.invalid_input("Unsupported format '#{value}'. Expected one of: #{names.join(", ")}")
        end
        block.call(format)
      end
    end
  end

  # Thrown when `--help` was handled, so the caller exits cleanly without the
  # command running.
  class HelpRequested < Exception
  end
end
