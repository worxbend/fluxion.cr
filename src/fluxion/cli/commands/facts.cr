module Fluxion::CLI
  # `fluxion facts` — what Fluxion detected about this machine.
  #
  # Every `when` guard is judged against exactly these values, so this is
  # where to look when a step is skipped, or selected, unexpectedly — and
  # where to find the word to write in a guard in the first place.
  class FactsCommand < Command
    def name : String
      "facts"
    end

    def summary : String
      "Show the host facts `when` conditions match against"
    end

    def usage : String
      "fluxion facts [--format text|json]"
    end

    @format = Format::Text

    def register(parser : OptionParser) : Nil
      format_option(parser, [Format::Text, Format::Json]) { |value| @format = value }
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      rows = FactsCommand.rows(deps.host_facts)

      case @format
      when .json? then puts rows.to_h { |row| {row.matcher, row.values} }.to_json
      else             render_text(rows)
      end

      ExitCode::Success
    end

    # One `when` matcher and every value it would match on this host. An
    # empty list is a fact that could not be detected, which matches nothing.
    record Row, matcher : String, values : Array(String)

    # Public and static so `doctor` prints the same facts the same way.
    def self.rows(facts : HostFacts) : Array(Row)
      gpus = facts.gpus
      [
        Row.new("distribution", facts.distribution_names),
        Row.new("os", [facts.family.try(&.config_name)].compact),
        Row.new("version", [facts.version].compact),
        Row.new("codename", [facts.codename].compact),
        Row.new("architecture", [facts.architecture.try(&.config_name)].compact),
        Row.new("hostname", [facts.hostname].compact),
        Row.new("gpu", gpus.nil? ? [] of String : (gpus.empty? ? ["none"] : gpus)),
        Row.new("chassis", [facts.chassis].compact),
        Row.new("virtualization", [facts.virtualization].compact),
      ]
    end

    private def render_text(rows : Array(Row)) : Nil
      width = rows.max_of(&.matcher.size)
      puts "#{Style.bold("WHEN".ljust(width))}  #{Style.bold("MATCHES")}"
      rows.each do |row|
        values = row.values.empty? ? Style.dim("(not detected — matches nothing)") : row.values.join(", ")
        puts "#{Style.cyan(row.matcher.ljust(width))}  #{values}"
      end
      puts
      puts Style.dim("env, commands and commandExists are read from the environment and PATH of the run.")
    end
  end
end
