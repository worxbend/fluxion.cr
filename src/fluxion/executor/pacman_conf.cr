module Fluxion::Executor
  # The repository sections of a pacman.conf, read and edited as text.
  #
  # pacman.conf belongs to the user and to the distribution, not to Fluxion:
  # it holds their comments, their options and the order of their
  # repositories, which is also their priority. So this never re-renders the
  # file. It finds the lines that make up one repository's section and
  # replaces, adds or removes exactly those, and every other byte stays where
  # it was.
  #
  # The reading rules are pacman's own (`ini.c`): a `#` starts a comment
  # anywhere on a line, surrounding whitespace means nothing, a line that is
  # `[name]` after that opens a section, and anything else with content is a
  # directive of the section above it. That is why `[cachyos-v3] ` with a
  # trailing space — which is how CachyOS ships it — is the same section as
  # `[cachyos-v3]`, where an exact-line `grep` saw two different things and a
  # second copy was appended.
  class PacmanConf
    OPTIONS = "options"

    # One `Key = Value` line, as pacman understands it.
    record Directive, key : String, value : String do
      def to_s(io : IO) : Nil
        io << @key << " = " << @value
      end
    end

    # Where a section sits: its header line, and the last line that is still
    # one of its directives. Comments and blank lines after that belong to
    # whatever follows, so removing a section never takes a neighbour's
    # heading comment with it.
    private record Span, name : String, first : Int32, last : Int32

    def initialize(@text : String)
      @lines = @text.lines(chomp: true)
    end

    # Whether an active section for `name` exists.
    def repository?(name : String) : Bool
      !spans(name).empty?
    end

    # The directives of `name`'s section in file order, or nil when the file
    # has no such section. A name that appears twice is nil as well: pacman
    # refuses to register a database twice, so that file is broken whatever
    # the sections say.
    def directives(name : String) : Array(Directive)?
      found = spans(name)
      return unless found.size == 1

      span = found.first
      @lines[(span.first + 1)..span.last].compact_map { |line| directive(line) }
    end

    # The file with `name` configured as exactly `directives`.
    #
    # An existing section is rewritten where it stands, because a
    # repository's position is its priority. A new one goes at the end, the
    # lowest priority, which is where a third-party repository belongs.
    def with_repository(name : String, directives : Array(Directive)) : String
      block = ["[#{name}]"] + directives.map(&.to_s)
      found = spans(name)
      lines = @lines.dup

      if found.empty?
        lines << "" unless lines.empty? || lines.last.strip.empty?
        lines.concat(block)
      else
        # Bottom up, so the earlier spans' line numbers stay true.
        found[1..].reverse_each { |span| cut(lines, span) }
        keep = found.first
        lines[keep.first..keep.last] = block
      end

      render(lines)
    end

    # The file with no section for `name`.
    def without_repository(name : String) : String
      found = spans(name)
      return @text if found.empty?

      lines = @lines.dup
      found.reverse_each { |span| cut(lines, span) }
      render(lines)
    end

    private def spans(name : String) : Array(Span)
      all_spans.select { |span| span.name == name }
    end

    private def all_spans : Array(Span)
      found = [] of Span
      header = nil.as({String, Int32}?)
      last = 0

      @lines.each_with_index do |line, index|
        if name = section_name(line)
          header.try { |open| found << Span.new(open[0], open[1], last) }
          header = {name, index}
          last = index
        elsif !meaning(line).empty?
          last = index
        end
      end

      header.try { |open| found << Span.new(open[0], open[1], last) }
      found.reject { |span| span.name == OPTIONS }
    end

    # Removes a span, and one of the two blank lines its removal would
    # otherwise leave touching each other.
    private def cut(lines : Array(String), span : Span) : Nil
      lines.delete_at(span.first..span.last)
      before = span.first > 0 ? lines[span.first - 1]? : nil
      after = lines[span.first]?
      return unless before && before.strip.empty?

      if after.nil?
        lines.delete_at(span.first - 1)
      elsif after.strip.empty?
        lines.delete_at(span.first)
      end
    end

    private def render(lines : Array(String)) : String
      lines.empty? ? "" : lines.join('\n') + "\n"
    end

    private def section_name(line : String) : String?
      text = meaning(line)
      return unless text.starts_with?('[') && text.ends_with?(']') && text.size > 2
      text[1..-2]
    end

    private def directive(line : String) : Directive?
      text = meaning(line)
      return if text.empty?
      key, _, value = text.partition('=')
      # Runs of whitespace inside a value mean what one space means, so a
      # hand-aligned `SigLevel    = Required   DatabaseOptional` compares
      # equal to the same setting written plainly.
      Directive.new(key.strip, value.split.join(' '))
    end

    # What pacman reads of a line: nothing after a `#`, no outer whitespace.
    private def meaning(line : String) : String
      line.partition('#')[0].strip
    end
  end
end
