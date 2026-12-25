module Fluxion::CLI
  # What one run did, item by item, gathered from the event stream.
  #
  # `RunSummary` holds totals. Everything that names an item — the failure
  # list after the TUI closes, `apply --format json`, the honest count of what
  # was left alone — needs the items themselves, and this is the one place
  # they are kept.
  class RunRecord
    include ExecutionListener

    # How many trailing lines of an item's output are worth keeping for a
    # failure report. The whole output is in the run log.
    OUTPUT_TAIL = 20

    record Item,
      phase : String?,
      step : String,
      key : String,
      result : StepResult,
      output_tail : Array(String) do
      # The category this outcome is counted under; see `RunCounts`.
      def category : String
        case outcome = result
        when StepResult::Success then "changed"
        when StepResult::Failure then "failed"
        when StepResult::DryRun  then "would-run"
        when StepResult::Paused  then "paused"
        when StepResult::Skipped
          outcome.in_place? ? "unchanged" : "skipped"
        else
          "unknown"
        end
      end
    end

    getter items = [] of Item

    # What the run told the reader to do that is no item's outcome: the
    # message of each phase that asks for a logout.
    getter logouts = [] of String

    # The phase a cancelled run stopped in front of, or "" when it stopped
    # with none left. Nil when the run was not cancelled.
    getter stopped_before : String?

    def initialize
      @phase = nil.as(String?)
      @tail = Deque(String).new
    end

    def on_event(event : ExecutionEvent) : Nil
      case event.kind
      when .phase_started?
        @phase = event.step_name
      when .phase_completed?, .phase_failed?
        @phase = nil
      when .cancelled?
        @phase = nil
        @stopped_before = event.item
      when .restart_required?
        @logouts << event.item
      when .item_started?
        @tail.clear
      when .item_output?
        remember(event.output_line)
      when .item_completed?
        record(event)
      end
    end

    def failures : Array(Item)
      @items.select(&.result.failure?)
    end

    # The checkpoints the run stopped at.
    def pauses : Array(Item)
      @items.select(&.result.is_a?(StepResult::Paused))
    end

    private def remember(line : String?) : Nil
      return if line.nil? || line.strip.empty?
      @tail.shift if @tail.size >= OUTPUT_TAIL
      @tail << line
    end

    private def record(event : ExecutionEvent) : Nil
      result = event.result
      return unless result
      @items << Item.new(@phase, event.step_name, event.item, result, @tail.to_a)
      @tail.clear
    end
  end

  # The closing tally, in the categories a user asks about: what did this run
  # change, what did it find already in place, what did it leave out on
  # purpose, and what went wrong.
  #
  # The numbers are the orchestrator's (`RunSummary`); this only sorts them.
  # "skipped" is kept for work that was left out — a `when` that does not hold
  # here, a checkpoint not reached — because lumping that in with "already
  # installed" is what made a converged run's summary unreadable. Which of
  # the two a skip is, the result says itself (`StepResult::Skipped#in_place?`).
  record RunCounts,
    changed : Int32,
    unchanged : Int32,
    skipped : Int32,
    failed : Int32,
    would_run : Int32,
    paused : Int32,
    blocked_phases : Int32 do
    def self.from(summary : Executor::RunSummary, record : RunRecord, profile : Profile) : self
      left_out = record.items.count { |item| item.category == "skipped" }
      new(
        changed: summary.succeeded,
        unchanged: summary.skipped - left_out,
        # Entries whose `when` did not match this host never became steps, so
        # no event mentions them; the profile is where they are counted.
        skipped: left_out + profile.skipped_plan_entries.size,
        failed: summary.failed,
        would_run: summary.dry_run,
        paused: summary.paused,
        blocked_phases: summary.blocked_phases.size,
      )
    end

    def to_json_object : Hash(String, Int32)
      {
        "changed"       => changed,
        "unchanged"     => unchanged,
        "skipped"       => skipped,
        "failed"        => failed,
        "wouldRun"      => would_run,
        "paused"        => paused,
        "blockedPhases" => blocked_phases,
      }
    end
  end

  # Sends every event to several listeners, in order.
  class FanOutListener
    include ExecutionListener

    def initialize(@listeners : Array(ExecutionListener))
    end

    def on_event(event : ExecutionEvent) : Nil
      @listeners.each(&.on_event(event))
    end
  end

  # An orchestrator whose runs are also watched by `observers`.
  #
  # The terminal UI hands the orchestrator its own listener, from inside
  # `TUI::App`, so there is no call site in the CLI where a second listener
  # could be added for a TUI run. Without one the run log and the failure
  # report existed only for `--no-tui` — and the TUI is exactly where output
  # disappears when the alternate screen closes.
  class ObservedOrchestrator < Executor::Orchestrator
    property observers = [] of ExecutionListener

    def run(profile : Profile, options : Executor::RunOptions, listener : ExecutionListener,
            cancellation : CancellationSignal = CancellationSignal.new) : Executor::RunSummary
      super(profile, options, FanOutListener.new([listener] + @observers), cancellation)
    end
  end
end
