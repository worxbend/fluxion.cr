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
          RunCounts.condition_skip?(outcome.reason) ? "skipped" : "unchanged"
        else
          "unknown"
        end
      end
    end

    getter items = [] of Item

    # Phases the orchestrator passed over whole because nothing about them
    # changed since a run that completed them.
    getter untouched_phases = [] of String

    def initialize(@profile : Profile)
      @phase = nil.as(String?)
      @phase_items = 0
      @tail = Deque(String).new
    end

    def on_event(event : ExecutionEvent) : Nil
      case event.kind
      when .phase_started?
        @phase = event.step_name
        @phase_items = 0
      when .phase_completed?
        @untouched_phases << event.step_name if @phase_items.zero? && declared_items(event.step_name) > 0
        @phase = nil
      when .phase_failed?, .cancelled?
        @phase = nil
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

    # Items in phases that were passed over whole. They produced no events, so
    # without this a fully converged run reads as a run that did nothing to
    # nothing.
    def untouched_items : Int32
      @untouched_phases.sum { |name| declared_items(name) }
    end

    private def declared_items(phase_name : String) : Int32
      @profile.phase?(phase_name).try(&.steps.sum(&.items.size)) || 0
    end

    private def remember(line : String?) : Nil
      return if line.nil? || line.strip.empty?
      @tail.shift if @tail.size >= OUTPUT_TAIL
      @tail << line
    end

    private def record(event : ExecutionEvent) : Nil
      result = event.result
      return unless result
      @phase_items += 1
      @items << Item.new(@phase, event.step_name, event.item, result, @tail.to_a)
      @tail.clear
    end
  end

  # The closing tally, in the categories a user asks about: what did this run
  # change, what did it find already in place, what did it leave out on
  # purpose, and what went wrong.
  #
  # The numbers are the orchestrator's (`RunSummary`); this only sorts them.
  # "skipped" is kept for work a `when` excluded, because lumping that in with
  # "already installed" is what made a converged run's summary unreadable.
  record RunCounts,
    changed : Int32,
    unchanged : Int32,
    skipped : Int32,
    failed : Int32,
    would_run : Int32,
    paused : Int32,
    blocked_phases : Int32 do
    # Reasons the orchestrator gives when a condition, not the host's state,
    # kept an item from running.
    CONDITION_REASON = /\A(when\b|condition\b)/i

    def self.condition_skip?(reason : String) : Bool
      reason.matches?(CONDITION_REASON)
    end

    def self.from(summary : Executor::RunSummary, record : RunRecord, profile : Profile) : self
      conditional = record.items.count { |item| item.category == "skipped" }
      new(
        changed: summary.succeeded,
        unchanged: summary.skipped - conditional + record.untouched_items,
        # Entries whose `when` did not match this host never became steps, so
        # no event mentions them; the profile is where they are counted.
        skipped: conditional + profile.skipped_plan_entries.size,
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
