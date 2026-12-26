module Fluxion::Executor
  # What a failed command is quoted as saying.
  #
  # The end of the output is where a command says why it failed, and a failure
  # message used to carry all of it: a cargo build or a makepkg run printed up
  # to half a megabyte in one block, with the error scrolled off the top of
  # the terminal by its own preamble. The tail is what gets read, so the tail
  # is what is shown; `--show-output` still streams every line as it arrives.
  module FailureOutput
    TAIL_LINES = 20

    # The line that stands in for what was cut. A message is plain text by
    # the time anything displays it, so whoever does — the reporter, which
    # can point at the run log instead — recognises the cut by this line.
    OMISSION = /\Alast \d+ lines of output \((?<omitted>\d+) earlier omitted, --show-output prints all\):\z/

    # A command's output arrives merged on `stdout`; `stderr` is where the
    # runner says how it ended the command itself — it timed out, it stopped
    # at the terminal. `ProcessResult#detail` is then that sentence alone,
    # and a build stopped at its timeout failed with "Process timed out
    # after 00:30:00" and not a line of what it had been doing. Both are
    # given here: the runner's sentence, then the end of the output.
    def self.of(result : ProcessResult, keep : Int32 = TAIL_LINES) : String
      verdict = result.stderr.strip
      output = verdict.empty? ? result.detail : result.stdout.strip
      lines = output.lines
      output = "#{omission(keep, lines.size - keep)}\n" + lines.last(keep).join('\n') if lines.size > keep

      {verdict, output}.reject(&.empty?).join('\n')
    end

    def self.omission(kept : Int32, omitted : Int32) : String
      "last #{kept} lines of output (#{omitted} earlier omitted, --show-output prints all):"
    end
  end

  # Turns one step into the work it represents.
  #
  # A step executor exists to produce commands. `apply` runs them, and both
  # `dry-run` and `apply --dry-run` print them — from the same method, so a
  # preview cannot describe something different from what runs.
  #
  # Kinds that need more than a command sequence (a verified download, an
  # atomic install) override `execute` and still supply `commands` for preview.
  abstract class StepExecutor
    abstract def supports?(step : Step) : Bool

    # The items this step tracks. Defaults to what the step itself declares;
    # overridden where execution order differs from declaration order.
    def items(step : Step) : Array(StepItem)
      step.items.map { |item| step_item(step, item) }
    end

    # Commands for one item, in order. Empty means there is nothing to do.
    abstract def commands(step : Step, item : StepItem) : Array(Command)

    # Runs one item. The default runs each command in order and stops at the
    # first that fails, because a later command in a sequence normally assumes
    # the earlier one worked.
    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      run_commands(step, item, runner) { |line| sink.call(line) }
    end

    # Runs this item's commands in order, stopping at the first failure.
    #
    # Named rather than left inline in `execute` so a subclass that adds its
    # own preconditions can still reach it, without depending on where it sits
    # in the hierarchy.
    def run_commands(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      run_sequence(item, commands(step, item), runner) { |line| sink.call(line) }
    end

    # Runs `sequence` for `item`, stopping at the first command that fails.
    #
    # Apart from `run_commands` for the kind whose real commands depend on
    # something only the host can answer, and so differ from the ones
    # `commands` previews.
    def run_sequence(item : StepItem, sequence : Array(Command), runner : ShellRunner, &sink : String ->) : StepResult
      started = Time.instant
      return StepResult::Success.new(item.key, Time.instant - started) if sequence.empty?

      sequence.each do |command|
        result = runner.run(command) { |line| sink.call(line) }
        next if command.success?(result.exit_code)

        return StepResult::Failure.new(
          item.key,
          failure_message(command, result),
          result.exit_code,
          Time.instant - started,
        )
      end

      StepResult::Success.new(item.key, Time.instant - started)
    end

    # Whether this item may be installed together with other items of the same
    # step through `#batch_command`. No kind batches unless it says so.
    def batches?(step : Step, item : StepItem) : Bool
      false
    end

    # One command that does the work of every item in `items`, all of which
    # `#batches?` accepted, or nil when there is no such command.
    #
    # The orchestrator decides which items go in — only the ones that would
    # otherwise run — and falls back to `#execute` per item when the command
    # fails, so a kind that batches keeps the per-item isolation for the case
    # that needs it.
    def batch_command(step : Step, items : Array(StepItem)) : Command?
      nil
    end

    # Commands to run, in order, in place of one that failed, and why.
    record Recovery, commands : Array(Command), reason : String

    # What to run instead when `batch_command` failed with `result`, before
    # giving up on the batch and installing one item at a time — or nil,
    # which is every kind's answer unless it knows a failure that different
    # commands for the same items get past. `runner` is for what only the
    # host can say about those commands.
    def batch_recovery(step : Step, items : Array(StepItem), result : ProcessResult, runner : ShellRunner) : Recovery?
      nil
    end

    # Told when the recovery failed as well, with what its last command
    # reported, before the items are tried one at a time.
    def batch_recovery_failed(step : Step, result : ProcessResult, runner : ShellRunner) : Nil
    end

    # What a dry run would do.
    def preview(step : Step, item : StepItem) : StepResult::DryRun
      StepResult::DryRun.new(item.key, commands(step, item).map(&.preview))
    end

    # What a dry run would do, for a kind that has to ask the host to know.
    #
    # Most kinds can say from the profile alone, and this is that answer. A
    # kind whose plan lives in another tool's config overrides it, runs that
    # tool's read-only mode through `runner`, and streams what it prints — or
    # returns a `Failure` when the tool refuses the plan, which is the dry run
    # finding out what the apply would have.
    def preview(step : Step, item : StepItem, runner : ShellRunner, &_sink : String ->) : StepResult
      preview(step, item)
    end

    # Success, or a Failure describing what the process reported.
    #
    # The kinds that override `execute` to run one specific tool all ended with
    # this same three-line tail, differing only in the label — nine copies, and
    # so nine chances to drop the elapsed time or the exit code from one of
    # them.
    protected def outcome(item : StepItem, result : ProcessResult,
                          started : Time::Instant, label : String) : StepResult
      elapsed = Time.instant - started
      return StepResult::Success.new(item.key, elapsed) if result.success?

      StepResult::Failure.new(item.key,
        "#{label} exited #{result.exit_code}: #{FailureOutput.of(result)}", result.exit_code, elapsed)
    end

    protected def failure(item : StepItem, error : Exception, prefix : String? = nil) : StepResult::Failure
      StepResult::Failure.new(item.key,
        prefix ? "#{prefix}: #{error.message}" : (error.message || error.class.name), 1)
    end

    private def failure_message(command : Command, result : ProcessResult) : String
      detail = FailureOutput.of(result)
      summary = "#{command.preview.join(' ')} exited #{result.exit_code}"
      detail.empty? ? summary : "#{summary}: #{detail}"
    end

    protected def step_item(step : Step, item : ItemRef) : StepItem
      StepItem.new(step.name, item.key, step.item_type, item.display,
        step.item_package_manager, step)
    end
  end

  # Picks the executor that handles a step.
  class ExecutorRegistry
    getter executors : Array(StepExecutor)

    def initialize(@executors : Array(StepExecutor) = [] of StepExecutor)
    end

    def self.default : self
      # One memory of a failed system upgrade for everything that goes
      # through pacman in this run.
      upgrades = PacmanUpgrades.new
      new([
        PackagesExecutor.new(upgrades),
        PackageRemovalExecutor.new,
        FlatpakExecutor.new,
        AurHelperExecutor.new(upgrades),
        ToolPackagesExecutor.new,
        SdkmanExecutor.new,
        SystemUpdateExecutor.new(upgrades),
        UserGroupsExecutor.new,
        GitConfigExecutor.new,
        GitRepoExecutor.new,
        SystemdUnitExecutor.new,
        SystemSettingExecutor.new,
        DefaultShellExecutor.new,
        ShellReloadExecutor.new,
        ShellCommandExecutor.new,
        ShellScriptExecutor.new,
        AssertExecutor.new,
        ManualExecutor.new,
        ToolchainExecutor.new,
        OhMyZshExecutor.new,
        FileWriteExecutor.new,
        AptRepositoryExecutor.new,
        RpmStyleRepositoryExecutor.new,
        PacmanRepositoryExecutor.new(upgrades),
        FlatpakRemoteExecutor.new,
        GpgKeyExecutor.new,
        DotbotExecutor.new,
        NerdFontsExecutor.new,
        BinstallerExecutor.new,
      ] of StepExecutor)
    end

    def <<(executor : StepExecutor) : self
      @executors << executor
      self
    end

    def for(step : Step) : StepExecutor?
      @executors.find(&.supports?(step))
    end
  end
end
