module Fluxion::CLI
  # Field-level help for a step kind, read out of the schema reference.
  #
  # `docs/config-schema.md` is compiled into the binary and looked up by
  # heading, so `fluxion explain pacman-packages` prints the same fields and
  # the same example the documentation does — there is one text, and a kind
  # whose section is missing fails a spec rather than shipping without help.
  # A second, hand-written copy for the terminal would have drifted from the
  # first within a release.
  module KindReference
    extend self

    SCHEMA = {{ read_file("#{__DIR__}/../../../docs/config-schema.md") }}

    # Parts of a profile that are not kinds but are asked about the same way.
    # The value is the heading the section opens with.
    TOPICS = {
      "profile" => "## Top-level fields",
      "target"  => "## `spec.target`",
      "policy"  => "## `spec.policy`",
      "vars"    => "## `spec.vars`",
      "phases"  => "## `spec.phases`",
      "step"    => "## Steps",
      "when"    => "### Conditions",
      "sources" => "## `spec.sources`",
    }

    # What every package kind shares, shown below a package kind's own section.
    PACKAGE_INTRODUCTION = "## Package kinds"

    HEADING = /\A(\#{1,6}) /

    # Everything `explain` can be asked about by name.
    def subjects : Array(String)
      Config::PlanKinds.ids + TOPICS.keys
    end

    # The reference text for a kind or a topic, or nil when there is none.
    def for(subject : String) : String?
      if heading = TOPICS[subject]?
        return section { |line| line == heading }
      end
      return unless kind = Config::PlanKinds.find(subject)

      # A kind's own section first, then the one it shares with its
      # neighbours: `### \`nerd-fonts\`` and `### Delegated tools: …`, or only
      # the shared one for kinds documented together, as the system package
      # managers are.
      title = "`#{kind.id}`"
      own = section { |line| line.matches?(HEADING) && line.sub(HEADING, "") == title }
      group = section { |line| line.matches?(HEADING) && line.includes?(title) && line.sub(HEADING, "") != title }
      parts = [own, group].compact
      return if parts.empty?

      if kind.category.packages?
        section(subsections: false) { |line| line == PACKAGE_INTRODUCTION }.try { |shared| parts << shared }
      end
      parts.join("\n\n")
    end

    # The first section whose heading the block accepts: that line and
    # everything under it, up to the next heading of the same or a higher
    # level, or a horizontal rule. Without `subsections` it ends at the next
    # heading of any level, which is how a chapter's introduction is read
    # without the sections it introduces.
    private def section(subsections : Bool = true, & : String -> Bool) : String?
      lines = SCHEMA.lines
      start = lines.index { |line| yield line }
      return unless start

      level = subsections ? (lines[start].match(HEADING).try(&.[1].size) || 1) : 6
      fenced = false
      body = lines[(start + 1)..].take_while do |line|
        fenced = !fenced if line.starts_with?("```")
        next true if fenced
        next false if line == "---"
        depth = line.match(HEADING).try(&.[1].size)
        depth.nil? || depth > level
      end

      ([lines[start]] + body).join('\n').strip
    end
  end
end
