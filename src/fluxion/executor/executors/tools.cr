module Fluxion::Executor
  # The external tools Fluxion delegates to, with their release digests.
  #
  # The digests are the point. Fluxion downloads these tools and then runs
  # them, so a release asset it cannot recognise is not installed — the catalog
  # is the trust anchor, not the fact that GitHub served the bytes.
  module KnownTools
    extend self

    record Spec,
      name : String,
      repository : String,
      version : String,
      asset_template : String,
      executable : String,
      digests : Hash(String, String) do
      # Release assets are named per platform, so the template is expanded
      # against the host rather than guessed.
      def asset(architecture : Architecture) : String
        asset_template
          .gsub("${name}", name)
          .gsub("${version}", version)
          .gsub("${os}", "linux")
          .gsub("${arch}", architecture.config_name)
      end

      def url(architecture : Architecture) : String
        "https://github.com/#{repository}/releases/download/#{version}/#{asset(architecture)}"
      end

      def digest(architecture : Architecture) : String?
        digests[asset(architecture)]?
      end
    end

    DOTBOT = Spec.new(
      name: "dotbot",
      repository: "worxbend/dotbot-go",
      version: DotbotStep::DEFAULT_INSTALLER_VERSION,
      asset_template: "dotbot-${os}-${arch}.tar.gz",
      executable: "dotbot",
      digests: {
        "dotbot-linux-amd64.tar.gz" => "a7229b8d098454ffeb2858ddcf1b63602dfc7be06e08b57c39d839c08f9dbd01",
        "dotbot-linux-arm64.tar.gz" => "21e94e915de43f2cbe086973437ec6a5f81e46ddbc5280707165c0ebb6090b45",
      },
    )

    NERD_FONTS = Spec.new(
      name: "nerd-fonts-installer",
      repository: "worxbend/nerd-fonts-installer",
      version: NerdFontsStep::DEFAULT_INSTALLER_VERSION,
      asset_template: "nerd-fonts-installer_${version}_${os}_${arch}.tar.gz",
      executable: "nerd-fonts-installer",
      digests: {
        "nerd-fonts-installer_v1.0.7_linux_amd64.tar.gz" => "0903de2304b07035794546256cbfbfe117a04c12d1e9ae92c544e8a9ee7bd8b2",
        "nerd-fonts-installer_v1.0.7_linux_arm64.tar.gz" => "49b30cf173b6a5465dcc7271ae19b5dddf083ba360cc51063121773ad3da6517",
      },
    )

    BINSTALLER = Spec.new(
      name: "binstaller",
      repository: "worxbend/binstaller",
      version: BinstallerProfileStep::DEFAULT_INSTALLER_VERSION,
      asset_template: "binstaller-${version}-${os}-${arch}.tar.gz",
      executable: "binstaller",
      digests: {
        "binstaller-v0.5.0-linux-amd64.tar.gz" => "3c7e544f6b95b16438f18745c8bb9550ebc84e18f6ca66175df8f12ddf7ad40b",
        "binstaller-v0.5.0-linux-arm64.tar.gz" => "5ad4874c8eba1ade1591ab2b2e84955f8c8c16c888f011330872d176ece2f631",
      },
    )

    def all : Array(Spec)
      [DOTBOT, NERD_FONTS, BINSTALLER]
    end
  end

  # Finds a delegated tool, downloading it only when the host has none.
  #
  # Resolution order matters: a copy already on PATH is used as-is and never
  # replaced. Fluxion is a bootstrapper, not a package manager for other
  # people's tools — if the user manages `dotbot` themselves, theirs wins.
  class ToolBroker
    include DownloadSupport

    def initialize(@runner : ShellRunner)
    end

    def self.cache_root : String
      File.join(Paths.cache_root, "tools")
    end

    # Where a tool would come from, without fetching anything. Backs
    # `fluxion tools list`.
    enum Source
      Path
      Cache
      Download
    end

    record Resolution, source : Source, path : String, spec : KnownTools::Spec

    def locate(spec : KnownTools::Spec) : Resolution
      if found = on_path(spec.executable)
        return Resolution.new(Source::Path, found, spec)
      end

      cached = cache_path(spec)
      return Resolution.new(Source::Cache, cached, spec) if usable?(cached)

      architecture = Host.architecture || Architecture::Amd64
      Resolution.new(Source::Download, spec.url(architecture), spec)
    end

    # Returns an executable path, downloading and verifying if necessary.
    def resolve(spec : KnownTools::Spec) : String
      resolution = locate(spec)
      return resolution.path unless resolution.source.download?

      install(spec)
    end

    # Yields an executable for a command that must leave the host as it found
    # it: `dry-run`, `status`, `diff`.
    #
    # Those commands still need the tool — its own plan is the only preview
    # worth showing, and the only thing that knows what a config would put
    # where. A copy on PATH or in the cache is used as it is. Otherwise the
    # release is fetched and verified exactly as `install` does it, but into a
    # scratch directory that goes away with the process, so a preview on a
    # fresh machine writes nothing under the user's home.
    def borrow(spec : KnownTools::Spec, & : String -> T) : T forall T
      resolution = locate(spec)
      return yield resolution.path unless resolution.source.download?

      yield Loans.fetch(spec.name) { |directory| publish(spec, File.join(directory, spec.executable)) }
    end

    def install(spec : KnownTools::Spec) : String
      publish(spec, cache_path(spec))
    end

    # Downloads the release, verifies it against the catalog and puts the
    # executable at `destination`.
    private def publish(spec : KnownTools::Spec, destination : String) : String
      architecture = Host.architecture || Architecture::Amd64
      asset = spec.asset(architecture)

      digest = spec.digest(architecture)
      unless digest
        # Refusing beats downloading something unverifiable: this tool is about
        # to be executed.
        raise TrustError.new(
          "#{asset} is not in Fluxion's trusted release-digest catalog")
      end

      with_workspace do |workspace|
        archive = File.join(workspace, asset)
        download(spec, architecture, archive, digest)

        member = Archive.members(archive).find { |entry| File.basename(entry.path) == spec.executable }
        unless member
          raise TrustError.new("#{asset} does not contain an executable named #{spec.executable}")
        end

        place(spec, archive, member.path, destination)
      end

      destination
    end

    # Extracts `member` of a verified archive to `destination`, atomically.
    #
    # The executable is staged beside its destination rather than inside the
    # workspace. The workspace lives under `TMPDIR`, which on a host with a
    # tmpfs `/tmp` — the systemd default — is a different filesystem from the
    # cache root, and renaming across filesystems fails with EXDEV. That
    # failure arrived as a `File::Error`, which is outside Fluxion's own error
    # set, so it slipped past every per-item `rescue error : Error` and aborted
    # the entire run instead of failing one step.
    #
    # The directory is created only now, with a verified archive in hand: a
    # download that fails leaves no empty directory behind to look like a
    # half-installed tool. Creating it is inside the `rescue` because a cache
    # root that cannot be created — something else already sits at that path,
    # or the directory above it is not writable — is a `File::Error` too.
    private def place(spec : KnownTools::Spec, archive : String, member : String,
                      destination : String) : Nil
      staged = "#{destination}.fluxion-#{Random::Secure.hex(8)}"
      Dir.mkdir_p(File.dirname(destination), 0o700)
      Archive.extract(archive, member, staged)
      File.chmod(staged, 0o700)
      # Rename last, and within the destination's own directory: the publish is
      # atomic, so a concurrent reader sees either no tool at all or the whole
      # one.
      File.rename(staged, destination)
    rescue error
      File.delete(staged) rescue nil if staged
      # A trust failure keeps its own type so its message stays truthful about
      # which thing went wrong: "this archive is not what the catalog
      # describes" is a different answer than "the filesystem refused the
      # write". Both reach the same exit code today, so the distinction is for
      # whoever reads the message.
      raise error if error.is_a?(Error)
      raise ExecutionError.new("Failed to install #{spec.name}: #{error.message}")
    end

    # The fetch, with the way out said next to the failure.
    #
    # "Could not fetch https://github.com/…" is accurate and leaves the reader
    # on a machine with no network, or behind a proxy GitHub is throttling,
    # with nothing to do next. There is something: the tool does not have to
    # come from Fluxion at all. A digest mismatch passes through untouched:
    # suggesting a way around bytes that are not the pinned release would be
    # the wrong advice.
    private def download(spec : KnownTools::Spec, architecture : Architecture,
                         archive : String, digest : String) : Nil
      downloader.download_verified(spec.url(architecture), archive,
        Checksum.new(ChecksumAlgorithm::Sha256, digest))
    rescue error : TrustError
      # First, because a trust error is an execution error too. The one trust
      # error that is really about reachability is the status code: a 403 or
      # 429 from a rate limit, a 5xx from an outage.
      raise error unless error.message.try(&.includes?("failed with HTTP"))
      raise ExecutionError.new(unreachable(spec, error.message))
    rescue error : ExecutionError
      raise ExecutionError.new(unreachable(spec, error.message))
    end

    private def unreachable(spec : KnownTools::Spec, cause : String?) : String
      "#{cause}. #{spec.name} #{spec.version} is downloaded from GitHub the first time it is needed; " \
      "check the network and run `fluxion tools install #{spec.name}`, " \
      "or put a #{spec.executable} you installed yourself on PATH"
    end

    private def cache_path(spec : KnownTools::Spec) : String
      File.join(ToolBroker.cache_root, spec.name, spec.version, spec.executable)
    end

    # One question, one answer. This used to ask the injected runner whether the
    # command existed and then walk `PATH` itself, so a substituted runner could
    # say yes while the second scan said no — the seam reporting a
    # contradiction with itself.
    private def on_path(executable : String) : String?
      @runner.resolve_command(executable)
    end

    private def usable?(path : String) : Bool
      info = File.info?(path)
      !info.nil? && info.file? && info.permissions.owner_execute?
    end
  end

  # Tools fetched for a read-only command, kept for the length of the process.
  #
  # `status` probes every delegated step and `dry-run` previews each one, so
  # without this a profile with three of them would download the same release
  # several times over in one command. Kept apart from the cache on purpose —
  # see `ToolBroker#borrow`.
  module Loans
    extend self

    # `status` runs its probes on several fibers at once; two of them asking
    # for the same tool must end up sharing one download.
    @@lock = Mutex.new
    @@root : String? = nil
    @@paths = {} of String => String

    def fetch(name : String, & : String -> String) : String
      @@lock.synchronize do
        @@paths[name]? || begin
          directory = File.join(root, name)
          Dir.mkdir_p(directory, 0o700)
          @@paths[name] = yield directory
        end
      end
    end

    private def root : String
      @@root ||= begin
        directory = File.tempname("fluxion-tools")
        # Exclusively: a directory already there would be somebody else's.
        Dir.mkdir(directory, 0o700)
        at_exit { FileUtils.rm_rf(directory) rescue nil }
        directory
      end
    rescue error : File::Error
      raise ExecutionError.new("Could not create a scratch directory for delegated tools: #{error.message}")
    end
  end

  # The kinds that hand their work to another tool.
  #
  # Each runs one delegated executable against that tool's own config file, so
  # the only things that differ between them are which tool, how long it may
  # take, and how its argument list is spelled. An item's key is the config it
  # stands for, which is what lets one step carry several.
  abstract class DelegatedToolExecutor < StepExecutor
    # A preview only reads and plans. One that has said nothing for this long
    # is waiting on a network that is not going to answer.
    PREVIEW_TIMEOUT = 2.minutes

    abstract def spec : KnownTools::Spec
    abstract def timeout : Time::Span
    abstract def config_label : String

    # The one place an invocation is built, for the run, the preview and the
    # probe alike, so none of them can describe a command the others do not
    # run. `config` is the item's: the step may list several.
    abstract def argv(step : Step, config : String, executable : String, preview : Bool) : Array(String)

    def commands(step : Step, item : StepItem) : Array(Command)
      [Command.new(argv(step, item.key, spec.executable, true), timeout: timeout)]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      started = Time.instant
      return missing_config(item) unless File.file?(item.key)

      resolution = broker(runner).locate(spec)
      announce(resolution) { |line| sink.call(line) }
      executable = resolution.source.download? ? broker(runner).install(spec) : resolution.path

      command = Command.new(argv(step, item.key, executable, false), timeout: timeout)
      result = runner.run(command) { |line| sink.call(line) }

      elapsed = Time.instant - started
      return StepResult::Success.new(item.key, elapsed) if result.success?

      # The whole command, not the tool's name: it is what a person pastes
      # into a terminal to see the failure for themselves.
      StepResult::Failure.new(item.key,
        "#{command.preview.join(' ')} exited #{result.exit_code}: #{closing_lines(result)}", result.exit_code, elapsed)
    rescue error : Error
      failure(item, error, "failed to prepare #{spec.name}")
    end

    # How much of a tool's output a failure message repeats.
    FAILURE_LINES = 12

    # The end of what the tool printed, which is where all three put the
    # reason. The whole of it is a download log for every binary or family in
    # the config, and as a failure message it buried the one line that
    # mattered; `--show-output` still shows everything.
    private def closing_lines(result : ProcessResult) : String
      lines = result.detail.lines.reject(&.blank?)
      return lines.join('\n') if lines.size <= FAILURE_LINES
      "#{FailureOutput.omission(FAILURE_LINES, lines.size - FAILURE_LINES)}\n" + lines.last(FAILURE_LINES).join('\n')
    end

    # Runs the tool's own plan and shows it.
    #
    # The argv alone — `binstaller plan --config …` — tells the reader which
    # program would run and nothing about what it would do. What it would do
    # is the whole question: which links replace existing files, which
    # symlinks need root, which families get downloaded. Only the tool knows,
    # and each of the three has a mode that says so without doing it.
    #
    # A plan the tool refuses is a failure, not a "would run": the same config
    # is about to be handed to the same tool for real. Not being able to get
    # the tool at all is different — that says nothing about the config — so
    # the preview falls back to the command line and says why.
    def preview(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      described = preview(step, item)
      return missing_config(item) unless File.file?(item.key)

      result = begin
        broker(runner).borrow(spec) do |executable|
          command = Command.new(argv(step, item.key, executable, true), timeout: PREVIEW_TIMEOUT)
          runner.run(command) { |line| sink.call(line) }
        end
      rescue error : Error
        sink.call("no preview from #{spec.name}: #{error.message}")
        return described
      end
      return described if result.success?

      # Its last line only: everything it printed is already on screen, right
      # above this message.
      verdict = result.detail.lines.reject(&.blank?).last?.try(&.strip)
      StepResult::Failure.new(item.key,
        "#{spec.name} rejected its own plan (exit #{result.exit_code})#{verdict ? ": #{verdict}" : ""}", result.exit_code)
    end

    # The seam, for the same reason `DownloadSupport#http_transport` is one: a
    # spec substitutes a broker that resolves to a scripted tool, which is the
    # only way to reach `execute` and `preview` without a network.
    protected def broker(runner : ShellRunner) : ToolBroker
      ToolBroker.new(runner)
    end

    private def missing_config(item : StepItem) : StepResult::Failure
      StepResult::Failure.new(item.key, "#{config_label} config not found: #{item.key}", 1)
    end

    # Says which copy is about to run when it is not the pinned one.
    #
    # A tool on PATH wins by design, and its version is whatever the user
    # installed — which may be older than the release these flags were checked
    # against, or another program of the same name altogether (Python Dotbot
    # is also `dotbot`). When that copy then rejects a flag, the line above
    # the error is what explains it.
    private def announce(resolution : ToolBroker::Resolution, & : String ->) : Nil
      return unless resolution.source.path?
      yield "using #{resolution.path} from PATH instead of the pinned #{spec.name} #{spec.version}"
    end
  end

  # `dotbot` — apply a dotfiles configuration.
  class DotbotExecutor < DelegatedToolExecutor
    TIMEOUT = 5.minutes

    def supports?(step : Step) : Bool
      step.is_a?(DotbotStep)
    end

    def spec : KnownTools::Spec
      KnownTools::DOTBOT
    end

    def timeout : Time::Span
      TIMEOUT
    end

    def config_label : String
      "dotbot"
    end

    # dotbot's own dry run, so the preview is its per-link plan rather than an
    # opaque command string. Same flag spelling as the run: the preview used
    # `-c` where `execute` used `--config`, and took its executable from a
    # `dotbotBinary` field the run ignored — so the two could name a
    # different program with a different flag.
    #
    # The flag is `--config-file`. dotbot-go has no `--config` (it answers
    # "unknown flag: --config" and exits 1), so every dotbot step failed, in
    # a preview and a run alike. No `--base-directory` is passed: dotbot-go
    # resolves link sources from the config file's own directory, as Python
    # dotbot does — which is also why a list of configs is one invocation
    # each rather than one with several `-c`: an overlay in a subdirectory
    # links relative to that subdirectory.
    def argv(step : Step, config : String, executable : String, preview : Bool) : Array(String)
      argv = [executable, "--config-file", config]
      argv << "--dry-run" if preview
      argv
    end
  end

  # `nerd-fonts` — install font families.
  class NerdFontsExecutor < DelegatedToolExecutor
    TIMEOUT = 15.minutes

    def supports?(step : Step) : Bool
      step.is_a?(NerdFontsStep)
    end

    def spec : KnownTools::Spec
      KnownTools::NERD_FONTS
    end

    def timeout : Time::Span
      TIMEOUT
    end

    def config_label : String
      "nerd-fonts"
    end

    # The installer's own dry run, so the preview is its per-family plan
    # rather than an opaque command string.
    def argv(step : Step, config : String, executable : String, preview : Bool) : Array(String)
      argv = [executable, "--config", config]
      argv << "--dry-run" if preview
      argv
    end
  end

  # `binstaller-profile` — hand binary distribution to binstaller.
  class BinstallerExecutor < DelegatedToolExecutor
    APPLY_TIMEOUT = 30.minutes

    def supports?(step : Step) : Bool
      step.is_a?(BinstallerProfileStep)
    end

    def spec : KnownTools::Spec
      KnownTools::BINSTALLER
    end

    def timeout : Time::Span
      APPLY_TIMEOUT
    end

    def config_label : String
      "binstaller"
    end

    # The one place a binstaller invocation is built.
    #
    # A preview must never be able to install anything, so it maps onto
    # binstaller's `plan`, never its `apply`. Everything else about the
    # invocation is identical to the run, because both come from here — the
    # preview used to assemble its own, omitting the lock flags entirely, so
    # `dry-run` described a different command than `apply` ran.
    def argv(step : Step, config : String, executable : String, preview : Bool) : Array(String)
      profile = step.as(BinstallerProfileStep)
      argv = [executable, preview ? "plan" : "apply", "--config", config]
      profile.only.each { |tool| argv.concat(["--only", tool]) }
      profile.skip.each { |tool| argv.concat(["--skip", tool]) }

      argv << "--locked" if profile.locked?
      # Outside the `locked?` branch: `lockFile` without `locked` used to be
      # accepted by the parser and then silently dropped here, so a profile
      # naming a lock file ran unlocked against whatever was current.
      profile.lock_file.try { |lock| argv.concat(["--lock-file", lock]) }
      argv
    end
  end
end
