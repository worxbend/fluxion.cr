module Fluxion::CLI
  # Commands that report on the host without changing it.
  abstract class ReportingCommand < Command
    @format = Format::Text
    @profile_name : String?
    @exit_code = false

    def register(parser : OptionParser) : Nil
      parser.on("--profile=NAME", "State name [default: the profile's metadata.name]") { |value| @profile_name = value }
      format_option(parser, [Format::Text, Format::Json]) { |value| @format = value }
    end

    # Shared by `status` and `diff`, which answer the same question for a
    # script: is this host what the profile describes?
    protected def exit_code_option(parser : OptionParser) : Nil
      parser.on("--exit-code",
        "Exit #{ExitCode::ChangesPending.value} when the host does not match the profile, 0 when it does") do
        @exit_code = true
      end
    end

    # Without `--exit-code` both commands exit 0 whatever they found, as they
    # always have: printing a difference is not a failure. With it, a
    # difference has a code of its own, the way `git diff --exit-code` does —
    # one a script can tell from "the profile would not load".
    protected def verdict(report : StatusReport) : ExitCode
      return ExitCode::Success unless @exit_code
      in_sync?(report) ? ExitCode::Success : ExitCode::ChangesPending
    end

    # Whether `apply` would find nothing to do.
    #
    # A state-only entry does not count. It is a record of something the
    # profile no longer declares — worth listing, but nothing `apply` would
    # act on, so counting it would leave a machine "out of sync" for good the
    # day a package was dropped from the profile.
    protected def in_sync?(report : StatusReport) : Bool
      report.changes.all?(&.classification.state_only?)
    end

    # The fields every report document opens with, so `status`, `diff`,
    # `plan` and `apply --format json` can be told apart and joined by the
    # same two keys.
    protected def document_header(report : StatusReport)
      {
        "profileName" => report.profile.name,
        "configPath"  => @globals.resolved_config_path,
        "inSync"      => in_sync?(report),
        "summary"     => report.summary,
      }
    end

    protected def build_report : StatusReport
      profile = load_profile
      StatusReport.build(profile, deps.runner,
        report_probes, deps.store, state_name(@profile_name, profile),
        deps.host_facts)
    end

    # A state-only entry stays listed on every run until something is done
    # about it, and nothing said what could be: `apply` leaves the package
    # where it is on purpose.
    protected def state_only_hint(report : StatusReport) : Nil
      return if report.count(StatusReport::Classification::StateOnly).zero?

      puts
      puts Style.dim("State-only entries were applied once and are no longer declared; apply leaves them alone.")
      puts Style.dim("  To remove a package, declare it again with state: absent.")
      puts Style.dim("  To drop the record and keep what is installed: fluxion state forget --item KEY")
    end

    protected def colour_for(classification : StatusReport::Classification, text : String) : String
      case classification
      in .installed?     then Style.green(text)
      in .missing?       then Style.yellow(text)
      in .state_only?    then Style.dim(text)
      in .unknown?       then Style.magenta(text)
      in .version_drift? then Style.cyan(text)
      end
    end

    protected def symbol_for(classification : StatusReport::Classification) : String
      case classification
      in .installed?     then Symbols.success
      in .missing?       then Symbols.pending
      in .state_only?    then Symbols.skipped
      in .unknown?       then Symbols.warning
      in .version_drift? then Symbols.arrow
      end
    end

    protected def entry_json(entry : StatusReport::Entry)
      {
        "step"         => entry.step,
        "key"          => entry.key,
        "displayName"  => entry.display,
        "type"         => entry.type,
        "status"       => entry.classification.label,
        "detail"       => entry.detail,
        "stateVersion" => entry.state_version,
        "liveVersion"  => entry.live_version,
      }
    end
  end
end
