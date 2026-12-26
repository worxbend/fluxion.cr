module Fluxion::CLI
  # `fluxion status` — live status for every configured item.
  class StatusCommand < ReportingCommand
    def name : String
      "status"
    end

    def summary : String
      "Show installation status for every item in a profile"
    end

    def usage : String
      "fluxion status [-c FILE] [--missing|--failed|--summary] [--exit-code] [--format text|json]"
    end

    @summary_only = false
    @filter : StatusReport::Classification?
    @failed = false

    def register(parser : OptionParser) : Nil
      super
      parser.on("--summary", "Print only the aggregate counts") { @summary_only = true }
      parser.on("--missing", "Show only configured items that are missing") do
        @filter = StatusReport::Classification::Missing
      end
      parser.on("--state-only", "Show only state entries the profile no longer declares") do
        @filter = StatusReport::Classification::StateOnly
      end
      parser.on("--version-drift", "Show only items whose live version differs") do
        @filter = StatusReport::Classification::VersionDrift
      end
      parser.on("--failed", "Show missing, unknown, and version-drift items") { @failed = true }
      exit_code_option(parser)
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      report = build_report
      entries = filtered(report)

      case @format
      when .json? then render_json(report, entries)
      else             render_text(report, entries)
      end

      verdict(report)
    end

    # The filters are deliberately not combinable: each answers one question,
    # and intersecting them produces a set nobody asked for.
    private def filtered(report : StatusReport) : Array(StatusReport::Entry)
      if @failed
        wanted = [StatusReport::Classification::Missing,
                  StatusReport::Classification::Unknown,
                  StatusReport::Classification::VersionDrift]
        return report.entries.select { |entry| wanted.includes?(entry.classification) }
      end

      if filter = @filter
        return report.entries.select(&.classification.== filter)
      end

      report.entries
    end

    private def render_text(report : StatusReport, entries : Array(StatusReport::Entry)) : Nil
      puts "Profile: #{Style.bold(report.profile.name)}"
      puts

      unless @summary_only
        if entries.empty?
          puts Style.dim("(no items match)")
        else
          width = Math.min(48, entries.max_of { |entry| "#{entry.step}/#{entry.display}".size })
          entries.each do |entry|
            label = Style.pad(Style.truncate("#{entry.step}/#{entry.display}", width), width)
            puts "#{colour_for(entry.classification, symbol_for(entry.classification))} " \
                 "#{label}  #{colour_for(entry.classification, entry.label)}  " \
                 "#{Style.dim(entry.detail)}"
          end
        end
        puts
      end

      counts = report.summary
      puts "#{Style.bold("Total:")}         #{counts["total"]}"
      puts "#{Style.green("Installed:")}     #{counts["installed"]}"
      puts "#{Style.yellow("Missing:")}       #{counts["missing"]}"
      puts "#{Style.dim("State-only:")}    #{counts["stateOnly"]}"
      puts "#{Style.magenta("Unknown:")}       #{counts["unknown"]}"
      puts "#{Style.cyan("Version drift:")} #{counts["versionDrift"]}"
      state_only_hint(report)
    end

    private def render_json(report : StatusReport, entries : Array(StatusReport::Entry)) : Nil
      # `--summary` promises the aggregate counts and nothing else, so the
      # listing is left out rather than emitted empty. An empty `items` next to
      # a `summary` counting forty-two of them is a document that contradicts
      # itself, and a program reading `items` would believe the wrong half.
      if @summary_only
        puts document_header(report).to_json
        return
      end

      puts document_header(report).merge({"items" => entries.map { |entry| entry_json(entry) }}).to_json
    end
  end
end
