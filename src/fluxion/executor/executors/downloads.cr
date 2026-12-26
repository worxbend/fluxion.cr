module Fluxion::Executor
  # Shared plumbing for kinds that fetch something before they can act.
  #
  # The ordering is deliberate everywhere it appears: download, verify, *then*
  # use. Nothing here hands an unverified path to anything that executes or
  # installs it.
  module DownloadSupport
    # Runs a block with a private scratch directory that is always removed.
    #
    # `mkdir`, not `mkdir_p`: the second is content with a directory that is
    # already there, and in /tmp that could be somebody else's. What is put
    # here is run, some of it as root.
    protected def with_workspace(& : String -> T) : T forall T
      directory = File.tempname("fluxion")
      Dir.mkdir(directory, 0o700)
      begin
        yield directory
      ensure
        FileUtils.rm_rf(directory) rescue nil
      end
    end

    # The seam. Overridable rather than a constructor argument because
    # `ExecutorRegistry.default` builds every executor with none — a spec
    # subclasses the executor it is exercising and returns a
    # `FakeHttpTransport`, which is what makes `execute` reachable without a
    # network.
    protected def http_transport : HttpTransport
      SystemHttpTransport.new
    end

    protected def downloader(max_bytes : Int64 = Downloader::MAX_ARTIFACT_BYTES) : Downloader
      Downloader.new(max_bytes, http_transport)
    end
  end

  # The `toolchain` and `oh-my-zsh` executors live in installers.cr.

  # `file-writes` — write files from inline content or a local source.
  #
  # All of the work is `FileWriter`'s, which the probe shares: what `status`
  # calls drift and what this writes are the same comparison.
  class FileWriteExecutor < StepExecutor
    def supports?(step : Step) : Bool
      step.is_a?(FileWriteStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      file = find(step, item)
      return [] of Command unless file

      preview = ["write", file.destination, file.content ? "content" : "source"]
      file.source.try { |source| preview << source }
      file.mode.try { |mode| preview.concat(["mode", mode]) }
      file.owner.try { |owner| preview.concat(["owner", owner]) }
      file.group.try { |group| preview.concat(["group", group]) }

      commands = [Command.new(preview)]
      # A dry run should not leave the reader guessing whether a directory
      # that is not there yet is their job or Fluxion's.
      FileWriter.missing_parent(file.destination).try do |parent|
        commands.unshift(Command.new(["mkdir", "-p", parent]))
      end
      commands
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      file = find(step, item)
      return StepResult::Success.new(item.key) unless file
      started = Time.instant

      outcome = FileWriter.new(runner).write(FileWriter.request(file))
      sink.call(describe(outcome, file.destination))

      StepResult::Success.new(item.key, Time.instant - started)
    rescue error : Error
      failure(item, error)
    end

    private def describe(outcome : FileWriter::Outcome, destination : String) : String
      case outcome
      in .unchanged? then "#{destination} is already as declared"
      in .repaired?  then "corrected the mode or ownership of #{destination}"
      in .written?   then "wrote #{destination}"
      end
    end

    private def find(step : Step, item : StepItem) : FileWriteItem?
      step.as(FileWriteStep).files.find { |file| file.item_key == item.key }
    end
  end
end
