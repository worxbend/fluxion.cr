module Fluxion::CLI
  # Everything that watches one `apply` besides the screen: the record of what
  # each item did, and the log file.
  #
  # One object so the plain reporter, the TUI and the JSON formats all end a
  # run the same way, from the same record.
  class RunObservation
    getter record : RunRecord
    getter log : RunLog?

    def initialize(@profile : Profile, @config_path : String,
                   @options : Executor::RunOptions, arguments : Array(String))
      @record = RunRecord.new(@profile)
      # A preview changes nothing, and that includes not leaving a file behind.
      @log = @options.read_only? ? nil : open_log(arguments)
    end

    def observers : Array(ExecutionListener)
      watching = [] of ExecutionListener
      watching << @record
      @log.try { |log| watching << log }
      watching
    end

    def counts(summary : Executor::RunSummary) : RunCounts
      RunCounts.from(summary, @record, @profile)
    end

    def report(summary : Executor::RunSummary) : RunReport
      RunReport.new(summary, counts(summary), @record, @log.try(&.path), @options.read_only?)
    end

    # Closes the log and returns what the machine-readable formats print.
    def finish(summary : Executor::RunSummary, code : ExitCode) : RunJson::Outcome
      tally = counts(summary)
      @log.try(&.finish(tally, code))
      RunJson::Outcome.new(@profile, @config_path, @options.read_only?, summary, tally, code,
        @log.try(&.path))
    end

    # The run never started — the user backed out of the selector — so the
    # log would be a header and nothing else.
    def discard : Nil
      @log.try { |log| File.delete(log.path) rescue nil }
    end

    private def open_log(arguments : Array(String)) : RunLog?
      RunLog.open(@profile.name, {
        "config"  => @config_path,
        "command" => (["fluxion", "apply"] + arguments).join(' '),
        "host"    => Host.facts.to_s,
      })
    end
  end
end
