module Fluxion::CLI
  # The command line as data: every command, its flags and its subcommands.
  #
  # Built by asking each command for the parser it really parses with, so a
  # completion script cannot offer a flag the binary refuses or miss one it
  # accepts. A hand-written script would have been stale the first time a
  # flag was added.
  module Completion
    record Flag,
      short : String?,
      long : String?,
      value : String?,
      description : String do
      # The words a value may take, when the flag's own help enumerates them
      # ("Output format: text, json"). Empty when it does not.
      def choices : Array(String)
        match = description.match(/: ([A-Za-z0-9_-]+(?:, [A-Za-z0-9_-]+)+)\z/)
        match ? match[1].split(", ") : [] of String
      end

      def takes_value? : Bool
        !value.nil?
      end

      # Whether the value names something on disk.
      def path? : Bool
        value.in?("FILE", "PATH", "DIR")
      end

      def names : Array(String)
        [short.try { |name| "-#{name}" }, long.try { |name| "--#{name}" }].compact
      end
    end

    class Node
      getter name : String
      getter summary : String
      getter flags : Array(Flag)
      getter children : Array(Node)

      # Words the first positional argument may be.
      getter arguments : Array(String)

      def initialize(@name, @summary, @flags, @children = [] of Node, @arguments = [] of String)
      end

      # Every node below this one with the words that lead to it, deepest
      # first, so a script matching on a prefix meets `state forget` before
      # `state`.
      def paths(prefix : Array(String) = [] of String) : Array({Array(String), Node})
        found = [] of {Array(String), Node}
        children.each do |child|
          found.concat(child.paths(prefix + [child.name]))
        end
        found << {prefix, self}
        found
      end
    end

    # Reads the flags back out of a parser's own help text.
    #
    # `OptionParser` keeps its flags private and formats them one per line,
    # with a long flag's description moved to the line below it.
    def self.flags(parser : OptionParser) : Array(Flag)
      flags = [] of Flag
      parser.to_s.each_line do |line|
        next unless line.starts_with?("    ")
        text = line.strip
        if text.starts_with?('-')
          spec, _, description = text.partition(/\s{2,}/)
          flags << parse_flag(spec, description)
        elsif last = flags.last?
          # A continuation line: the description of the flag above.
          flags[-1] = last.copy_with(description: "#{last.description} #{text}".strip)
        end
      end
      flags
    end

    private def self.parse_flag(spec : String, description : String) : Flag
      short = long = value = nil
      spec.split(", ").each do |form|
        name, _, argument = form.partition(/[ =]/)
        value ||= argument.presence
        if name.starts_with?("--")
          long = name.lchop("--")
        else
          short = name.lchop('-')
        end
      end
      Flag.new(short, long, value, description)
    end

    def self.tree(commands : Array(Command), globals : GlobalOptions) : Node
      root_parser = OptionParser.new do |options|
        globals.register(options)
        options.on("-h", "--help", "Print help") { }
        options.on("-V", "--version", "Print the version") { }
      end
      Node.new("fluxion", "", flags(root_parser), commands.map { |command| node(command) })
    end

    private def self.node(command : Command) : Node
      Node.new(command.name, command.summary, flags(command.option_parser),
        command.subcommands.map { |child| node(child) }, command.positional_choices)
    end
  end
end
