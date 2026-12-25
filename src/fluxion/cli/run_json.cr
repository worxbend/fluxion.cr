module Fluxion::CLI
  # The machine-readable forms of a run: one JSON document at the end, or one
  # JSON object per event as it happens.
  module RunJson
    extend self

    # Everything the closing document needs, gathered once the run is over.
    record Outcome,
      profile : Profile,
      config_path : String,
      read_only : Bool,
      summary : Executor::RunSummary,
      counts : RunCounts,
      exit_code : ExitCode,
      log_path : String?

    # `--format json`: the whole run as one document.
    def document(outcome : Outcome, items : Array(RunRecord::Item)) : String
      JSON.build do |json|
        json.object do
          outcome_fields(json, outcome)
          json.field "items" do
            json.array { items.each { |entry| json.object { item_fields(json, entry) } } }
          end
        end
      end
    end

    # One item's outcome. The same keys `status`, `diff` and `plan` use for an
    # item (`step`, `key`), so a script can join the four.
    def item_fields(json : JSON::Builder, entry : RunRecord::Item) : Nil
      json.field "phase", entry.phase
      json.field "step", entry.step
      json.field "key", entry.key
      json.field "result", entry.category

      case result = entry.result
      when StepResult::Success
        json.field "elapsedMs", result.elapsed.total_milliseconds.round.to_i64
        json.field "version", result.detected_version
      when StepResult::Failure
        json.field "exitCode", result.exit_code
        json.field "message", result.error_message
        json.field "elapsedMs", result.elapsed.total_milliseconds.round.to_i64
        json.field "outputTail", entry.output_tail
      when StepResult::Skipped
        json.field "reason", result.reason
      when StepResult::DryRun
        json.field "command", result.would_execute
        json.field "commands", result.commands
      when StepResult::Paused
        json.field "exitCode", result.exit_code
        json.field "message", result.message
      end
    end

    def outcome_fields(json : JSON::Builder, outcome : Outcome) : Nil
      json.field "profileName", outcome.profile.name
      json.field "configPath", outcome.config_path
      json.field "mode", outcome.read_only ? "dry-run" : "apply"
      json.field "exitCode", outcome.exit_code.value
      json.field "ok", outcome.summary.ok?
      json.field "summary", outcome.counts.to_json_object
      json.field "failedPhases", outcome.summary.failed_phases
      json.field "blockedPhases", outcome.summary.blocked_phases
      json.field "nextPhase", outcome.summary.next_phase
      json.field "logFile", outcome.log_path
    end

    # `--format ndjson`: one line per event, flushed as it is written, so a
    # supervisor sees progress rather than a document at the end.
    class EventStream
      include ExecutionListener

      def initialize(@output : IO)
        @phase = nil.as(String?)
      end

      def on_event(event : ExecutionEvent) : Nil
        case event.kind
        when .phase_started?
          @phase = event.step_name
          emit(event, "phase-started") { |json| json.field "phase", event.step_name }
        when .phase_completed?
          emit(event, "phase-completed") { |json| json.field "phase", event.step_name }
          @phase = nil
        when .phase_failed?
          emit(event, "phase-failed") { |json| json.field "phase", event.step_name }
          @phase = nil
        when .phase_blocked?
          emit(event, "phase-blocked") do |json|
            json.field "phase", event.step_name
            json.field "blockedBy", event.item
          end
        when .restart_required?
          emit(event, "restart-required") do |json|
            json.field "phase", event.step_name
            json.field "message", event.item
          end
        when .step_started?
          emit(event, "step-started") do |json|
            json.field "phase", @phase
            json.field "step", event.step_name
          end
        when .item_started?
          emit(event, "item-started") do |json|
            json.field "phase", @phase
            json.field "step", event.step_name
            json.field "key", event.item
          end
        when .item_output?
          emit(event, "item-output") do |json|
            json.field "step", event.step_name
            json.field "key", event.item
            json.field "line", event.output_line
          end
        when .item_completed?
          item_completed(event)
        when .cancelled?
          emit(event, "cancelled") { |json| json.field "nextPhase", event.item.presence }
        end
      end

      # The closing line: what `--format json` prints, without the items the
      # stream has already carried.
      def finish(outcome : Outcome) : Nil
        line = JSON.build do |json|
          json.object do
            json.field "event", "summary"
            RunJson.outcome_fields(json, outcome)
          end
        end
        @output.puts line
        @output.flush
      end

      private def item_completed(event : ExecutionEvent) : Nil
        result = event.result
        return unless result
        entry = RunRecord::Item.new(@phase, event.step_name, event.item, result, [] of String)
        emit(event, "item-completed") { |json| RunJson.item_fields(json, entry) }
      end

      private def emit(event : ExecutionEvent, name : String, & : JSON::Builder ->) : Nil
        line = JSON.build do |json|
          json.object do
            json.field "event", name
            json.field "time", event.timestamp.to_rfc3339
            yield json
          end
        end
        @output.puts line
        @output.flush
      end
    end
  end
end
