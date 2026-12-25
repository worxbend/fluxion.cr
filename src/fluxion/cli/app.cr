module Fluxion::CLI
  # The `fluxion` entry point: picks a subcommand and maps whatever escapes it
  # to an exit code.
  class App
    getter globals : GlobalOptions
    getter output : IO
    getter error_output : IO

    # The composition root: the one place the real runner and state store are
    # chosen, so a spec can build an App with fakes and drive any command.
    getter deps : Deps

    def initialize(@globals : GlobalOptions = GlobalOptions.new,
                   @output : IO = STDOUT,
                   @error_output : IO = STDERR,
                   @deps : Deps = Deps.new)
    end

    def commands : Array(Command)
      [
        ApplyCommand.new(@globals, @output, @error_output, @deps),
        DryRunCommand.new(@globals, @output, @error_output, @deps),
        PlanCommand.new(@globals, @output, @error_output, @deps),
        StatusCommand.new(@globals, @output, @error_output, @deps),
        DiffCommand.new(@globals, @output, @error_output, @deps),
        ExplainCommand.new(@globals, @output, @error_output, @deps),
        DoctorCommand.new(@globals, @output, @error_output, @deps),
        LintCommand.new(@globals, @output, @error_output, @deps),
        StateCommand.new(@globals, @output, @error_output, @deps),
        ReportCommand.new(@globals, @output, @error_output, @deps),
        ToolsCommand.new(@globals, @output, @error_output, @deps),
        PinCommand.new(@globals, @output, @error_output, @deps),
        RegistryCommand.new(@globals, @output, @error_output, @deps),
        RemoteLsCommand.new(@globals, @output, @error_output, @deps),
        GenerateCommand.new(@globals, @output, @error_output, @deps),
        SnapshotCommand.new(@globals, @output, @error_output, @deps),
        ImportCommand.new(@globals, @output, @error_output, @deps),
        ValidateCommand.new(@globals, @output, @error_output, @deps),
        ListCommand.new(@globals, @output, @error_output, @deps),
        GraphCommand.new(@globals, @output, @error_output, @deps),
        KindsCommand.new(@globals, @output, @error_output, @deps),
        FactsCommand.new(@globals, @output, @error_output, @deps),
        RenderCommand.new(@globals, @output, @error_output, @deps),
        SchemaCommand.new(@globals, @output, @error_output, @deps),
        SpinnersCommand.new(@globals, @output, @error_output, @deps),
        CompletionCommand.new(@globals, @output, @error_output, @deps),
      ] of Command
    end

    # Global flags that take a value as a separate argument.
    VALUE_FLAGS = %w[-c --config]

    # Moves global flags written before the command to after it, where the
    # command's own parser reads them.
    #
    # `fluxion -c x.yaml apply` is how kubectl, git and docker users type it,
    # and it used to fail with "Unknown command '-c'". `--help` and
    # `--version` are left alone: before a command they are about `fluxion`.
    def self.hoist_command(arguments : Array(String)) : Array(String)
      leading = [] of String
      index = 0
      while index < arguments.size
        argument = arguments[index]
        break unless argument.starts_with?('-')
        return arguments if argument.in?("-h", "--help", "-V", "--version")

        leading << argument
        if VALUE_FLAGS.includes?(argument) && index + 1 < arguments.size
          leading << arguments[index + 1]
          index += 1
        end
        index += 1
      end

      return arguments if leading.empty? || index >= arguments.size
      [arguments[index]] + arguments[(index + 1)..] + leading
    end

    def run(arguments : Array(String)) : ExitCode
      arguments = App.hoist_command(arguments)
      first = arguments.first?

      case first
      when nil
        print_usage(@output)
        return ExitCode::Success
      when "-h", "--help", "help"
        print_usage(@output)
        return ExitCode::Success
      when "-V", "--version", "version"
        @output.puts "fluxion #{VERSION}"
        return ExitCode::Success
      end

      command = commands.find { |candidate| candidate.name == first }
      unless command
        @error_output.puts "#{Style.red("Error:")} Unknown command '#{first}'"
        if suggestion = Levenshtein.find(first, commands.map(&.name))
          @error_output.puts "       Did you mean '#{suggestion}'?"
        end
        @error_output.puts
        print_usage(@error_output)
        return ExitCode::InvalidInput
      end

      command.run(arguments[1..])
    rescue HelpRequested
      ExitCode::Success
    rescue error : IO::Error
      # stdout closed early, which is what `fluxion kinds | head` looks like.
      # Reporting it would print an error the user cannot act on, to a pipe
      # that is already gone.
      #
      # Only that one case. `File::Error`, `Socket::*` and `IO::TimeoutError`
      # are all `IO::Error` subclasses, so rescuing the class outright reported
      # an unreachable host or an unreadable file as a successful run — which
      # is what CI branches on. Anything that is not a broken pipe is re-raised
      # and classified by `exit_code_for` like every other failure.
      raise error unless App.broken_pipe?(error)
      ExitCode::Success
    rescue error : Exception
      report(error)
    end

    # A write that failed because the reader went away.
    #
    # Deliberately narrow, and deliberately public so a spec can pin it: the
    # difference between this and `IO::Error` is the difference between exit 0
    # and a reported failure.
    def self.broken_pipe?(error : IO::Error) : Bool
      error.os_error == Errno::EPIPE
    end

    # Prints one line, never a stack trace: a profile with a typo is a normal
    # outcome, and burying the message under a backtrace helps nobody.
    private def report(error : Exception) : ExitCode
      message = error.message.presence || error.class.name
      @error_output.puts "#{Style.red("Error:")} #{Executor::Redaction.sanitize(message)}"

      if @globals.verbose?
        error.backtrace?.try { |backtrace| @error_output.puts Style.dim(backtrace.join('\n')) }
      end

      CLI.exit_code_for(error)
    end

    def print_usage(io : IO = @output) : Nil
      io.puts Style.bold("fluxion") + " — turn a fresh Linux machine into your machine"
      io.puts
      io.puts Style.bold("Usage:")
      io.puts "  fluxion [global options] <command> [options]"
      io.puts
      io.puts Style.bold("Commands:")

      width = commands.max_of(&.name.size)
      commands.each do |command|
        io.puts "  #{Style.cyan(command.name.ljust(width))}  #{command.summary}"
      end

      io.puts
      io.puts Style.bold("Global options:")
      io.puts "  -c, --config=PATH  Profile file or directory; repeat to add overlays."
      io.puts "                     Without it: $FLUXION_CONFIG, then ./fluxion.yaml,"
      io.puts "                     then ~/.config/fluxion/default.yaml"
      io.puts "      --no-tui       Use plain stdout instead of the terminal UI"
      io.puts "  -v, --verbose      More detailed output"
      io.puts "      --color        Force coloured output"
      io.puts "      --no-color     Disable coloured output"
      io.puts "  -h, --help         Print help for a command"
      io.puts "  -V, --version      Print the version"
      io.puts
      io.puts Style.dim("Run 'fluxion <command> --help' for command-specific options.")
    end
  end
end
