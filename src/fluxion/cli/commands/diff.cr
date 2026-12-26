module Fluxion::CLI
  # `fluxion diff` — what differs from the host, omitting what already matches.
  class DiffCommand < ReportingCommand
    def name : String
      "diff"
    end

    def summary : String
      "Show what would change on this host"
    end

    def usage : String
      "fluxion diff [-c FILE] [--exit-code] [--format text|json]"
    end

    def register(parser : OptionParser) : Nil
      super
      exit_code_option(parser)
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      report = build_report

      case @format
      when .json? then render_json(report)
      else             render_text(report)
      end

      verdict(report)
    end

    private def render_text(report : StatusReport) : Nil
      puts "Diff for profile: #{Style.bold(report.profile.name)}"
      puts

      changes = report.changes
      if changes.empty?
        puts "#{Style.green(Symbols.success)} No changes detected."
        return
      end

      # Grouped by what `apply` would do about it, so the answer to "what
      # will this do" is one block rather than scattered through a list.
      StatusReport::Entry::HEADINGS.each do |heading|
        group = changes.select(&.heading.== heading)
        next if group.empty?

        puts colour_for(group.first.classification, "#{heading}:")
        group.each do |entry|
          puts "  #{Symbols.bullet} #{entry.display} #{Style.dim("(#{entry.type})")}: #{Style.dim(entry.detail)}"
        end
        puts
      end

      # The verdict `--exit-code` gives, said in words: a record of something
      # no longer declared is listed above and is nothing `apply` would act on.
      return unless in_sync?(report)
      puts "#{Style.green(Symbols.success)} Nothing to apply: the host matches the profile."
      state_only_hint(report)
    end

    private def render_json(report : StatusReport) : Nil
      puts document_header(report).merge({"changes" => report.changes.map { |entry| entry_json(entry) }}).to_json
    end
  end
end
