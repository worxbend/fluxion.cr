module Fluxion::CLI
  # Turns a failed item into the few lines worth reading about it.
  #
  # An executor reports a failed command as one string — the command, its exit
  # code and everything it printed, up to half a megabyte. Printed whole, a
  # failed AUR build scrolled the rest of the run off the screen. What a
  # person needs first is which command, what code, and how it ended; the
  # rest is in the run log.
  module FailureView
    extend self

    # `<command> exited <code>`, then what the command printed: after a colon
    # on the same line, or on the lines below it. Executors write both.
    COMMAND_FAILURE = /\A(?<command>.+?) exited (?<code>-?\d+)(?:(?:: |\n)(?<detail>.*))?\z/m

    # Output lines shown for one failure.
    TAIL_LINES = 20

    # A command line longer than this is a package list, not something to read.
    COMMAND_WIDTH = 400

    # The lines to print under a failed item: the command when the message
    # names one, then the end of its output. `logged` says whether a run log
    # holds the lines left out, which is where the reader is then sent.
    def lines(result : StepResult::Failure, live_tail : Array(String) = [] of String,
              logged : Bool = true) : Array(String)
      match = COMMAND_FAILURE.match(result.error_message)
      return tail(result.error_message.lines, logged) unless match

      lines = ["$ #{Style.truncate(match["command"].gsub(/\s+/, ' '), COMMAND_WIDTH)}"]
      detail = match["detail"]?.try(&.lines) || [] of String
      lines.concat(tail(detail.empty? ? live_tail : detail, logged))
    end

    # The last `TAIL_LINES`, under one line saying how many came before.
    #
    # An executor that quotes a long output has already cut it, and says so in
    # a line of its own (`Executor::FailureOutput`). That line is replaced
    # rather than repeated — two counts for one cut, one pointing at a flag
    # and one at a file, read as two different things having been left out.
    # Whatever stands before it is the executor's own words and is kept.
    private def tail(lines : Array(String), logged : Bool) : Array(String)
      kept = lines.map(&.rstrip).reject(&.empty?)
      cut = kept.index(&.matches?(Executor::FailureOutput::OMISSION))
      head = cut ? kept[0...cut] : [] of String
      body = cut ? kept[(cut + 1)..] : kept
      omitted = cut ? Executor::FailureOutput::OMISSION.match!(kept[cut])["omitted"].to_i : 0

      if body.size > TAIL_LINES
        omitted += body.size - TAIL_LINES
        body = body.last(TAIL_LINES)
      end
      return head + body if omitted == 0

      note = logged ? "earlier lines are in the run log" : "earlier lines omitted"
      head + ["… #{omitted} #{note}"] + body
    end
  end

  # Renders execution events to a terminal as the run happens.
  #
  # Each item opens a line and closes it with its outcome, so progress is
  # visible on one screen rather than scrolling past. A success stays one
  # line. A failure is followed by the command that failed and the end of its
  # output, which is what makes it diagnosable without a flag or a rerun.
  class Reporter
    include ExecutionListener

    # Lines Fluxion itself writes into an item's output: a wait, a change of
    # plan, or something done to the system that the item's name does not
    # say. Shown even without `--show-output`: hidden, a package manager lock
    # held by another process looked like a hung run for up to fifteen
    # minutes, and adding a repository upgraded the whole system — and
    # replaced /etc/pacman.conf — behind a line that read "chaotic-aur ... ok".
    #
    # Matched by wording because an output line carries nothing else; each
    # alternative has a spec that produces the line with the code that writes
    # it, so rewording one fails there.
    NOTICE = Regex.union(
      /locked by another process/,
      /is a stale lock/,
      /installing \d+ together exited/,
      /sync databases are older than the mirrors/,
      /the previous version is kept as/,
      /and upgrading \(pacman -Syu\)/,
    )

    # Whether to echo each command's own output. Off by default: a package
    # manager's progress bars bury Fluxion's structure.
    property? stream_output : Bool

    def initialize(@output : IO = STDOUT, @stream_output : Bool = false)
      @open_item = false
      @spinner = Spinner.new(@output)
      @pending_phase = nil.as(String?)
      @tail = Deque(String).new
      @item = nil.as(String?)
    end

    def on_event(event : ExecutionEvent) : Nil
      case event.kind
      in .phase_started?    then phase_started(event)
      in .phase_completed?  then phase_completed(event)
      in .phase_failed?     then phase_failed(event)
      in .phase_blocked?    then phase_blocked(event)
      in .restart_required? then restart_required(event)
      in .step_started?     then step_started(event)
      in .step_completed?   then nil
      in .item_started?     then item_started(event)
      in .item_output?      then item_output(event)
      in .item_completed?   then item_completed(event)
      in .cancelled?        then cancelled(event)
      in .error?            then nil # already reported by ItemCompleted
      end
    end

    # The heading is held back until the phase does something. A phase with
    # nothing in it — every step dropped for this host when the profile was
    # read — then reads as one line saying so, instead of an empty
    # `[PHASE]`/`[DONE]` pair that looked like work done.
    private def phase_started(event : ExecutionEvent) : Nil
      close_item
      @pending_phase = event.step_name
    end

    private def open_phase : Nil
      name = @pending_phase
      return unless name
      @pending_phase = nil
      @output.puts
      @output.puts "#{Style.bold_blue("[PHASE]")} #{Style.bold(name)}"
    end

    private def phase_completed(event : ExecutionEvent) : Nil
      close_item
      if @pending_phase
        @pending_phase = nil
        @output.puts
        @output.puts "#{Style.dim("[SKIP]")} #{event.step_name} #{Style.dim("has no steps for this host")}"
        return
      end
      @output.puts "#{Style.bold_blue("[DONE]")} #{event.step_name}"
    end

    private def phase_failed(event : ExecutionEvent) : Nil
      close_item
      open_phase
      @output.puts "#{Style.bold_red("[FAIL]")} phase #{event.step_name}"
    end

    private def phase_blocked(event : ExecutionEvent) : Nil
      close_item
      @output.puts "#{Style.yellow("[BLOCK]")} #{event.step_name} #{Style.dim("waits for #{event.item}")}"
    end

    private def restart_required(event : ExecutionEvent) : Nil
      close_item
      @output.puts
      @output.puts Style.bold_yellow("#{Symbols.warning} Restart required")
      event.item.each_line { |line| @output.puts "  #{line}" }
    end

    private def step_started(event : ExecutionEvent) : Nil
      close_item
      open_phase
      @output.puts "  #{Style.cyan(event.step_name)}"
    end

    private def item_started(event : ExecutionEvent) : Nil
      close_item
      open_phase
      @tail.clear
      # Left open so the outcome lands on the same line; the spinner animates
      # that line in place until it does.
      @spinner.start(event.item)
      @open_item = true
      @item = event.item
    end

    private def item_output(event : ExecutionEvent) : Nil
      line = event.output_line
      return if line.nil? || line.strip.empty?

      @tail.shift if @tail.size >= FailureView::TAIL_LINES
      @tail << line
      return unless @stream_output || line.matches?(NOTICE)
      close_item
      @output.puts "        #{Style.dim(line)}"
    end

    private def item_completed(event : ExecutionEvent) : Nil
      result = event.result
      return unless result
      open_phase

      case result
      when StepResult::Success
        finish "#{Style.green(Symbols.success)} #{Style.green("ok")}#{elapsed(result.elapsed)}"
      when StepResult::Failure
        finish "#{Style.red(Symbols.failure)} #{Style.red("failed")} #{Style.dim("(exit #{result.exit_code})")}"
        # With `--show-output` the output is already on screen, so only the
        # command is repeated under the failure.
        shown = FailureView.lines(result, @stream_output ? [] of String : @tail.to_a)
        shown = shown.first(1) if @stream_output && shown.first?.try(&.starts_with?("$ "))
        Reporter.print_failure_lines(@output, shown)
      when StepResult::Skipped
        finish "#{Style.dim(Symbols.skipped)} #{Style.dim("skipped: #{result.reason}")}"
      when StepResult::DryRun
        finish Style.cyan("would run")
        result.commands.each { |command| @output.puts "        #{Style.dim("$ #{command.join(' ')}")}" }
      when StepResult::Paused
        finish "#{Style.bold_yellow(Symbols.paused)} #{Style.bold_yellow("paused")}"
        result.message.each_line { |line| @output.puts "        #{line}" }
      end
      @tail.clear
      # An outcome reported for something that never started as an item — a
      # checkpoint already passed — must not borrow the last item's name.
      @item = nil
    end

    def self.print_failure_lines(io : IO, lines : Array(String)) : Nil
      lines.each do |line|
        io.puts "        #{line.starts_with?("$ ") ? Style.dim(line) : Style.red(line)}"
      end
    end

    private def cancelled(event : ExecutionEvent) : Nil
      close_item
      @output.puts
      @output.puts Style.bold_yellow("#{Symbols.warning} Stopped at your request; state was saved")
      @output.puts "  #{Style.dim("Next phase: #{event.item}")}" unless event.item.empty?
    end

    # Prints the closing half of an open item line.
    #
    # Output or a notice printed since the item started has ended that line.
    # The outcome then names the item again: under a screenful of a package
    # manager's output a bare "failed" says nothing about what did, and a
    # line that reads `name ... failed` is what a script greps for.
    private def finish(text : String) : Nil
      if @open_item
        @spinner.stop
        @output.puts text
        @open_item = false
      elsif item = @item
        @output.puts "#{Spinner::INDENT}#{Style.dim(Symbols.running)} #{item} ... #{text}"
      else
        @output.puts "      #{text}"
      end
    end

    private def close_item : Nil
      return unless @open_item
      @spinner.stop
      @output.puts
      @open_item = false
    end

    private def elapsed(span : Time::Span) : String
      return "" if span < 100.milliseconds
      Style.dim(" (#{"%.1f" % span.total_seconds}s)")
    end

    # Ends whatever line is open, before something else writes to the output.
    def close : Nil
      close_item
    end
  end

  # The end-of-run report: the tally, what failed, and where the log is.
  #
  # Separate from `Reporter` because the terminal UI needs it too. When the
  # alternate screen closes, everything the TUI showed is gone; this is what
  # is left on the normal screen to act on.
  class RunReport
    def initialize(@summary : Executor::RunSummary, @counts : RunCounts,
                   @record : RunRecord, @log_path : String?, @read_only : Bool)
    end

    # `details` repeats what the plain reporter printed as it went and the
    # terminal UI only showed: each failure's command and output, and why the
    # run stopped where it did. After the TUI nothing else has said it.
    def print(io : IO, details : Bool = false, verbose : Bool = false) : Nil
      io.puts
      io.puts "#{Style.bold("Summary:")} #{tally.join(Style.dim(" · "))}"
      print_failures(io, details)
      print_stops(io) if details

      unless @summary.failed_phases.empty?
        io.puts Style.red("Failed phases: #{@summary.failed_phases.join(", ")}")
      end
      unless @summary.blocked_phases.empty?
        io.puts Style.yellow("Blocked phases: #{@summary.blocked_phases.join(", ")}")
      end
      @summary.warnings.each { |warning| io.puts Style.bold_yellow("Warning: #{warning}") }

      # After a clean run the log is not worth a line; after a failed one it
      # is the next thing to open. So it is after a run that stopped part-way
      # in the terminal UI: the screen that showed what ran is gone.
      path = @log_path
      wanted = verbose || @summary.failed > 0 || !@summary.failed_phases.empty? || (details && @summary.resumable?)
      io.puts "#{Style.dim("Log:")} #{path}" if path && wanted
    end

    # Why the run stopped before the end, in the words the profile gave for
    # it. A checkpoint's message is the instruction — "log out and back in",
    # "reboot, then run again" — and in the terminal UI it was one row of a
    # tree that closed with the screen, leaving "1 paused" and nothing to do.
    private def print_stops(io : IO) : Nil
      @record.pauses.each do |entry|
        io.puts Style.bold_yellow("#{Symbols.paused} Paused at #{entry.step}")
        entry.result.as(StepResult::Paused).message.each_line { |line| io.puts "  #{line}" }
      end
      @record.logouts.each do |message|
        io.puts Style.bold_yellow("#{Symbols.warning} Restart required")
        message.each_line { |line| io.puts "  #{line}" }
      end
      @record.stopped_before.try do |phase|
        io.puts Style.bold_yellow("#{Symbols.warning} Stopped at your request; state was saved")
        io.puts "  #{Style.dim("Next phase: #{phase}")}" unless phase.empty?
      end
    end

    # Every category is always shown, zero or not, so the line has the same
    # shape on every run and a script can read any count from it.
    private def tally : Array(String)
      parts = [] of String
      parts << (@read_only ? Style.cyan("#{@counts.would_run} would run") : Style.green("#{@counts.changed} changed"))
      parts << Style.dim("#{@counts.unchanged} unchanged")
      parts << Style.dim("#{@counts.skipped} skipped")
      parts << (@counts.failed > 0 ? Style.red("#{@counts.failed} failed") : Style.dim("0 failed"))
      parts << Style.bold_yellow("#{@counts.paused} paused") if @counts.paused > 0
      parts
    end

    private def print_failures(io : IO, details : Bool) : Nil
      failures = @record.failures
      return if failures.empty?

      io.puts Style.red("Failed items:")
      failures.each do |entry|
        result = entry.result.as(StepResult::Failure)
        io.puts "  #{Style.red(Symbols.failure)} #{entry.step}/#{entry.key} #{Style.dim("(exit #{result.exit_code})")}"
        next unless details
        Reporter.print_failure_lines(io, FailureView.lines(result, entry.output_tail, logged: !@log_path.nil?))
      end
    end
  end
end
