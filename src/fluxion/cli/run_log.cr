module Fluxion::CLI
  # Writes everything a run did to a file, as it happens.
  #
  # The reporter shows a run's shape and hides command output; the TUI shows
  # the output and then closes. Either way, an hour after a failed bootstrap
  # there was nothing left that said which command failed or what it printed.
  # The log is the answer that survives: every phase, step and item, every
  # line a command wrote, and every outcome with its exit code.
  #
  # Output lines arrive already redacted by the shell runner, so nothing a
  # step marked sensitive reaches the file.
  class RunLog
    include ExecutionListener

    DIRECTORY_MODE = 0o700
    FILE_MODE      = 0o600

    # Logs kept per machine. A log is a few kilobytes and a bootstrap is run a
    # handful of times, so this is months of history without growing forever.
    KEEP = 50

    getter path : String

    # Opens a log for this run, or returns nil when the directory cannot be
    # written. A run must never fail, or be refused, over its own log.
    def self.open(profile_name : String, details : Hash(String, String),
                  root : String = Paths.run_log_root, now : Time = Time.utc) : self?
      Dir.mkdir_p(root, DIRECTORY_MODE)
      slug = profile_name.gsub(/[^A-Za-z0-9._-]/, "-")
      path = File.join(root, "#{now.to_s("%Y%m%dT%H%M%SZ")}-#{slug}-#{Process.pid}.log")
      file = File.open(path, "w", perm: File::Permissions.new(FILE_MODE))
      prune(root)
      new(path, file, profile_name, details, now)
    rescue File::Error
      nil
    end

    # Removes the oldest logs beyond `KEEP`. The names sort by time.
    def self.prune(root : String, keep : Int32 = KEEP) : Nil
      logs = Dir.children(root).select(&.ends_with?(".log")).sort!
      logs.first({logs.size - keep, 0}.max).each do |name|
        File.delete(File.join(root, name)) rescue nil
      end
    end

    def initialize(@path : String, @file : File, profile_name : String,
                   details : Hash(String, String), started : Time)
      @failed = false
      write "# fluxion #{VERSION} run log"
      write "# started: #{started.to_rfc3339}"
      write "# profile: #{profile_name}"
      details.each { |key, value| write "# #{key}: #{value}" }
      write ""
    end

    def on_event(event : ExecutionEvent) : Nil
      case event.kind
      in .phase_started?    then stamp event, "phase #{event.step_name}: started"
      in .phase_completed?  then stamp event, "phase #{event.step_name}: completed"
      in .phase_failed?     then stamp event, "phase #{event.step_name}: FAILED"
      in .phase_blocked?    then stamp event, "phase #{event.step_name}: blocked by #{event.item}"
      in .restart_required? then stamp event, "restart required after #{event.step_name}: #{event.item}"
      in .step_started?     then stamp event, "step #{event.step_name}"
      in .step_completed?   then nil
      in .item_started?     then stamp event, "item #{event.step_name}/#{event.item}: started"
      in .item_output?      then event.output_line.try { |line| write "           | #{line}" }
      in .item_completed?   then item_completed(event)
      in .cancelled?        then stamp event, "cancelled; next phase: #{event.item}"
      in .error?            then nil
      end
    end

    # The closing lines, written once the exit code is known.
    def finish(counts : RunCounts, exit_code : ExitCode) : Nil
      write ""
      write "# summary: #{counts.changed} changed, #{counts.unchanged} unchanged, " \
            "#{counts.skipped} skipped, #{counts.failed} failed, #{counts.blocked_phases} blocked phases"
      write "# exit code: #{exit_code.value}"
      @file.close
    rescue IO::Error
      nil
    end

    private def item_completed(event : ExecutionEvent) : Nil
      label = "item #{event.step_name}/#{event.item}"
      case result = event.result
      when StepResult::Success
        stamp event, "#{label}: ok (#{"%.1f" % result.elapsed.total_seconds}s)"
      when StepResult::Skipped
        stamp event, "#{label}: skipped: #{result.reason}"
      when StepResult::DryRun
        stamp event, "#{label}: would run: #{result.commands.join("; ", &.join(' '))}"
      when StepResult::Paused
        stamp event, "#{label}: paused (exit #{result.exit_code}): #{result.message}"
      when StepResult::Failure
        stamp event, "#{label}: FAILED (exit #{result.exit_code})"
        result.error_message.each_line { |line| write "           ! #{line}" }
      end
    end

    private def stamp(event : ExecutionEvent, text : String) : Nil
      write "#{event.timestamp.to_s("%H:%M:%S")}   #{text}"
    end

    # Flushed per line: the log exists for the run that dies half way, and a
    # buffer would die with it.
    private def write(line : String) : Nil
      return if @failed
      @file.puts line
      @file.flush
    rescue IO::Error
      # A full disk, most likely. The run carries on without its log.
      @failed = true
    end
  end
end
