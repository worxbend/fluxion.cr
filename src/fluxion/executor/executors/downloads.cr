module Fluxion::Executor
  # Shared plumbing for kinds that fetch something before they can act.
  #
  # The ordering is deliberate everywhere it appears: download, verify, *then*
  # use. Nothing here hands an unverified path to anything that executes or
  # installs it.
  module DownloadSupport
    # Runs a block with a private scratch directory that is always removed.
    protected def with_workspace(& : String -> T) : T forall T
      directory = File.tempname("fluxion")
      Dir.mkdir_p(directory, 0o700)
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
      [Command.new(preview)]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &_sink : String ->) : StepResult
      file = find(step, item)
      return StepResult::Success.new(item.key) unless file
      started = Time.instant

      content = if inline = file.content
                  inline
                else
                  read_source(file.source.not_nil!)
                end

      Installer.new(runner).write(content, file.destination,
        file.mode || "0644", file.owner, file.group)

      StepResult::Success.new(item.key, Time.instant - started)
    rescue error : Error
      failure(item, error)
    end

    # `File.exists?` is also true for a directory, a FIFO and a socket. Reading
    # a directory or a socket raises `IO::Error` — which is not a
    # `Fluxion::Error`, so it escaped both this executor's rescue and the
    # orchestrator's and took the whole run down instead of failing one item.
    # A FIFO does not even raise: `File.read` on one blocks until something
    # opens the other end, so the run would hang with no explanation. Requiring
    # a regular file answers both.
    # `File.info?` follows symlinks, matching what `File.read` itself does, so
    # a symlink pointing at a regular file is still copied.
    private def read_source(source : String) : String
      info = File.info?(source)
      raise ExecutionError.new("source file not found: #{source}") unless info
      raise ExecutionError.new("source is not a regular file: #{source}") unless info.file?
      File.read(source)
    rescue error : IO::Error
      # A regular file the user cannot read raises `File::Error`, an `IO::Error`
      # subclass, which would otherwise escape the same way. The two raises
      # above are `ExecutionError`s and so pass through this clause untouched.
      raise ExecutionError.new("could not read source file #{source}: #{error.message}")
    end

    private def find(step : Step, item : StepItem) : FileWriteItem?
      step.as(FileWriteStep).files.find { |file| file.item_key == item.key }
    end
  end
end
