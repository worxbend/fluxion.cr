module Fluxion::CLI
  # A command that dispatches to subcommands.
  #
  # Bare invocation prints its own subcommands rather than doing something:
  # `fluxion state` with no verb is a question, not an instruction.
  abstract class GroupCommand < Command
    def run(arguments : Array(String)) : ExitCode
      index = verb_index(arguments)
      verb = index.try { |position| arguments[position] }

      # `--help` beside a verb is a question about that verb, and goes to its
      # own parser: answered here, `fluxion state forget --help` listed the
      # subcommands and no flag of `forget` could be found from the terminal.
      if verb.nil?
        @globals.color = false if arguments.includes?("--no-color")
        @globals.apply_color!
        print_subcommands
        return ExitCode::Success
      end

      command = subcommands.find { |candidate| candidate.name == verb }
      unless command
        raise Failure.invalid_input(
          "Unknown #{name} subcommand '#{verb}'. Try: #{subcommands.map(&.name).join(", ")}")
      end

      command.output = @output
      command.error_output = @error_output
      command.deps = @deps
      command.invoked_as = "#{invoked_as} #{verb}"
      # The verb is removed and everything around it kept, so flags on either
      # side reach the subcommand's own parser.
      remaining = arguments.dup
      remaining.delete_at(index.not_nil!)
      command.run(remaining)
    end

    # Global flags may precede the verb, so the subcommand is the first
    # argument that is neither a flag nor the value of one: in
    # `fluxion state -c my.yaml show` the verb is `show`.
    private def verb_index(arguments : Array(String)) : Int32?
      index = 0
      while index < arguments.size
        argument = arguments[index]
        return index unless argument.starts_with?('-')
        index += App::VALUE_FLAGS.includes?(argument) ? 2 : 1
      end
      nil
    end

    private def print_subcommands : Nil
      puts "#{Style.bold("fluxion #{name}")} — #{summary}"
      puts
      puts Style.bold("Subcommands:")
      width = subcommands.max_of(&.name.size)
      subcommands.each do |command|
        puts "  #{Style.cyan(command.name.ljust(width))}  #{command.summary}"
      end
    end
  end
end
