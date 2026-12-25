module Fluxion::Executor
  # What a `pacman-repository` step wants pacman.conf to say, as one answer
  # the executor and the probe both read — so "is it done" and "what would be
  # written" cannot drift apart.
  module PacmanRepositoryState
    # SigLevel first, as pacman.conf writes it; then the servers in the order
    # pacman will try them.
    def self.directives(step : PacmanRepositoryStep) : Array(PacmanConf::Directive)
      found = [] of PacmanConf::Directive
      step.sig_level.try { |level| found << PacmanConf::Directive.new("SigLevel", level.split.join(' ')) }
      step.server.try { |server| found << PacmanConf::Directive.new("Server", server) }
      step.include_path.try { |path| found << PacmanConf::Directive.new("Include", path) }
      found
    end

    # `text` with the step applied. The same string back when there is
    # nothing to change — including when the section is already there under
    # different spacing or comments, which are the user's to keep.
    def self.render(step : PacmanRepositoryStep, text : String) : String
      conf = PacmanConf.new(text)
      return conf.without_repository(step.repository) unless step.enabled?
      return text if conf.directives(step.repository) == directives(step)
      conf.with_repository(step.repository, directives(step))
    end

    def self.configured?(step : PacmanRepositoryStep, text : String) : Bool
      render(step, text) == text
    end

    DEFAULT_DATABASE_PATH = "/var/lib/pacman"
    DATABASE_PATH         = /^\s*DBPath\s*=\s*(\S.*?)\s*$/

    # Whether pacman has ever fetched the repository's database.
    #
    # The section in pacman.conf is half of a configured repository. A run
    # stopped after writing it, or whose upgrade then failed, leaves the
    # section and no database, and `pacman -S` of anything in the repository
    # answers "database file does not exist". Judged by the text alone that
    # state read as done and was never repaired.
    #
    # Where there is no sync directory at all pacman has never synchronised
    # with anything, and the question is not this repository's.
    def self.synchronised?(step : PacmanRepositoryStep, text : String) : Bool
      root = text.each_line.compact_map { |line| DATABASE_PATH.match(line).try(&.[1]) }.first? || DEFAULT_DATABASE_PATH
      directory = File.join(root, "sync")
      !Dir.exists?(directory) || File.exists?(File.join(directory, "#{step.repository}.db"))
    end
  end

  # Whether pacman trusts a key: present in its keyring and valid there,
  # which for a third-party key means locally signed.
  module PacmanKeyring
    HOME = "/etc/pacman.d/gnupg"

    # Validity `f` (full) is what `pacman-key --lsign-key` gives a key, and
    # `u` (ultimate) is the keyring's own master key.
    TRUSTED = {"f", "u"}

    # Read with gpg directly, unprivileged: the keyring is world-readable, and
    # `pacman-key --list-keys` only wraps the same call in root checks.
    def self.trusted?(runner : ShellRunner, fingerprint : Fingerprint, timeout : Time::Span = PROBE_TIMEOUT) : Bool
      result = runner.run(Command.new(
        ["gpg", "--homedir", HOME, "--no-permission-warning", "--batch", "--with-colons",
         "--list-keys", fingerprint.value], timeout: timeout))
      return false unless result.success?

      result.stdout.each_line.any? do |line|
        fields = line.split(':')
        fields[0]? == "pub" && TRUSTED.includes?(fields[1]?)
      end
    end
  end

  # `pacman-repository` — one repository's section in the shared
  # /etc/pacman.conf.
  #
  # Unlike the other repository kinds this edits a file it does not own, and
  # one that every pacman command reads: a section pacman cannot use breaks
  # not this repository but all of them. So the edit is the smallest one that
  # says what the profile says, it is parsed by pacman's own reader before it
  # goes live, the file it replaces is kept beside it, and it is taken back
  # out if pacman cannot synchronise with it.
  class PacmanRepositoryExecutor < StepExecutor
    include RepositorySupport

    MAX_CONFIG_BYTES = 4 * 1024 * 1024

    STAGED_SUFFIX = ".fluxion-new"
    BACKUP_SUFFIX = ".fluxion-backup"

    COMMAND_TIMEOUT = 1.minute

    # What pacman prints when the refresh half of `-Syu` fails, as opposed to
    # the upgrade after it.
    SYNC_FAILED = "failed to synchronize"

    def initialize(@upgrades : PacmanUpgrades = PacmanUpgrades.new)
    end

    def supports?(step : Step) : Bool
      step.is_a?(PacmanRepositoryStep)
    end

    def commands(step : Step, item : StepItem) : Array(Command)
      repository = step.as(PacmanRepositoryStep)
      section = "[#{repository.repository}]"
      return [Command.new(["remove", section, "from", repository.config])] unless repository.enabled?

      preview = [] of String
      repository.signing_key.try do |key|
        preview.concat(["pacman-key", "--lsign-key", key.fingerprint.value, "then"])
      end
      preview.concat(["write", section, "to", repository.config, "then"])
      [Command.new(preview + PackageActionTable::PACMAN_SYU)]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      repository = step.as(PacmanRepositoryStep)
      started = Time.instant

      current = read_config(repository.config)
      desired = PacmanRepositoryState.render(repository, current)

      # Before the section: pacman must already trust the key when it first
      # synchronises with the repository.
      if repository.enabled? && (key = repository.signing_key)
        trust(key, runner, sink)
      end
      if desired == current
        done = !repository.enabled? || PacmanRepositoryState.synchronised?(repository, current)
        return StepResult::Success.new(item.key, Time.instant - started) if done

        # The section is there and its database is not. Nothing was written
        # this time, so there is nothing of this run's to take back either.
        return synchronise(repository, item, runner, started, sink, written: false)
      end

      sink.call("writing #{repository.config}; the previous version is kept as #{backup_path(repository)}")
      replace_config(repository, desired, runner)
      return StepResult::Success.new(item.key, Time.instant - started) unless repository.enabled?

      synchronise(repository, item, runner, started, sink, written: true)
    rescue error : Error
      failure(item, error)
    end

    # Refreshes the databases and upgrades in the same transaction.
    #
    # The new repository's database has to be fetched before anything can be
    # installed from it, and pacman can only refresh all of them at once.
    # Stopping there — `pacman -Sy` — would leave every later `pacman -S`
    # installing against databases newer than the system, which is the
    # partial upgrade Arch does not support; so the upgrade comes with it.
    private def synchronise(repository : PacmanRepositoryStep, item : StepItem, runner : ShellRunner,
                            started : Time::Instant, sink : Proc(String, Nil), written : Bool) : StepResult
      sink.call("synchronising with the new repository and upgrading (pacman -Syu)")
      command, result = @upgrades.run(runner, SystemUpdateStep::DEFAULT_TIMEOUT) { |line| sink.call(line) }
      return StepResult::Success.new(item.key, Time.instant - started) if command.success?(result.exit_code)

      unless result.stdout.downcase.includes?(SYNC_FAILED)
        return StepResult::Failure.new(item.key,
          "[#{repository.repository}] is configured, but the upgrade after it failed: #{result.detail}",
          result.exit_code, Time.instant - started)
      end

      unless written
        return StepResult::Failure.new(item.key,
          "pacman could not synchronise with [#{repository.repository}], which #{repository.config} " \
          "already configures: #{result.detail}", result.exit_code, Time.instant - started)
      end

      # A repository pacman cannot reach or verify fails every later sync of
      # every repository, so it does not stay.
      restore_backup(repository, runner)
      StepResult::Failure.new(item.key,
        "pacman could not synchronise with [#{repository.repository}] configured, " \
        "so #{repository.config} was put back as it was: #{result.detail}",
        result.exit_code, Time.instant - started)
    end

    # Makes pacman trust the repository's key, unless it already does.
    #
    # A key file is checked against the declared fingerprint before pacman
    # sees it, and a keyserver is asked for the fingerprint itself, so in
    # both cases the only key that can end up signed is the one the profile
    # names.
    private def trust(key : PacmanSigningKey, runner : ShellRunner, sink : Proc(String, Nil)) : Nil
      return if PacmanKeyring.trusted?(runner, key.fingerprint, COMMAND_TIMEOUT)

      fingerprint = key.fingerprint.value
      if url = key.url
        add_key_file(url, key.fingerprint, runner, sink)
      else
        sink.call("receiving key #{fingerprint}")
        argv = ["sudo", "pacman-key"]
        key.keyserver.try { |server| argv.concat(["--keyserver", server]) }
        sudo!(runner, argv + ["--recv-keys", fingerprint], "receive key #{fingerprint}", KEY_TIMEOUT)
      end

      sink.call("locally signing key #{fingerprint}")
      sudo!(runner, ["sudo", "pacman-key", "--lsign-key", fingerprint], "locally sign key #{fingerprint}", KEY_TIMEOUT)
    end

    private def add_key_file(url : String, fingerprint : Fingerprint, runner : ShellRunner,
                             sink : Proc(String, Nil)) : Nil
      with_workspace do |workspace|
        source = File.join(workspace, "key.asc")
        sink.call("fetching #{PublicUrl.from(url)}")
        fetch_key_file(url, source)
        fingerprint_mismatch(source, fingerprint, runner).try { |problem| raise TrustError.new(problem) }
        sudo!(runner, ["sudo", "pacman-key", "--add", source], "add key #{fingerprint.value}", KEY_TIMEOUT)
      end
    end

    # Stages the new file beside the old one, has pacman parse it there,
    # keeps the old one, and renames the new one over it. Beside it, so the
    # rename stays on one filesystem and is atomic: pacman, or a reader in
    # another terminal, sees the old file or the new one and never half.
    private def replace_config(repository : PacmanRepositoryStep, content : String, runner : ShellRunner) : Nil
      config = repository.config
      staged = config + STAGED_SUFFIX
      # Created exclusively: root copies this file over pacman.conf.
      temporary = File.tempfile("fluxion-pacman-conf", &.print(content)).path

      begin
        sudo!(runner, ["sudo", "install", "-m", "0644", "-o", "root", "-g", "root", "--", temporary, staged],
          "stage #{config}")
        validate(repository, staged, runner)
        if File.exists?(config)
          sudo!(runner, ["sudo", "cp", "-p", "--", config, backup_path(repository)], "back up #{config}")
        end
        sudo!(runner, ["sudo", "mv", "-f", "-T", "--", staged, config], "replace #{config}")
      rescue error
        runner.run(Command.new(["sudo", "rm", "-f", "--", staged], timeout: COMMAND_TIMEOUT))
        raise error
      ensure
        File.delete(temporary) rescue nil
      end
    end

    # Asks pacman's own reader about the staged file: that it parses, that
    # the repository is in it exactly as often as it should be, and that an
    # enabled one has a server. An `Include` naming a mirrorlist with every
    # line commented out parses perfectly well and then fails every sync.
    private def validate(repository : PacmanRepositoryStep, staged : String, runner : ShellRunner) : Nil
      name = repository.repository
      listing = runner.run(Command.new(["pacman-conf", "--config", staged, "--repo-list"], timeout: COMMAND_TIMEOUT))
      unless listing.success?
        raise ExecutionError.new(
          "pacman cannot read the edited #{repository.config}, which was left untouched: #{listing.detail}")
      end

      count = listing.stdout.lines.count { |line| line.strip == name }
      expected = repository.enabled? ? 1 : 0
      unless count == expected
        raise ExecutionError.new(
          "the edited #{repository.config} would list [#{name}] #{count} times instead of #{expected}; it was left untouched")
      end
      return unless repository.enabled?

      section = runner.run(Command.new(["pacman-conf", "--config", staged, "--repo", name], timeout: COMMAND_TIMEOUT))
      return if section.success? && section.stdout.lines.any?(&.starts_with?("Server = "))

      raise ExecutionError.new(
        "[#{name}] would have no servers, and pacman refuses to synchronise at all while a repository has none; " \
        "#{repository.config} was left untouched")
    end

    private def restore_backup(repository : PacmanRepositoryStep, runner : ShellRunner) : Nil
      config = repository.config
      staged = config + STAGED_SUFFIX
      sudo!(runner, ["sudo", "cp", "-p", "--", backup_path(repository), staged], "restore #{config}")
      sudo!(runner, ["sudo", "mv", "-f", "-T", "--", staged, config], "restore #{config}")
    end

    private def backup_path(repository : PacmanRepositoryStep) : String
      repository.config + BACKUP_SUFFIX
    end

    private def sudo!(runner : ShellRunner, argv : Array(String), description : String,
                      timeout : Time::Span = COMMAND_TIMEOUT) : Nil
      result = runner.run(Command.new(argv, timeout: timeout))
      return if result.success?
      raise ExecutionError.new("Failed to #{description}: #{result.detail.presence || "exit #{result.exit_code}"}")
    end

    # Bounded, and only ever a regular file: the content read here is written
    # back as root.
    private def read_config(path : String) : String
      info = File.info?(path, follow_symlinks: false)
      return "" unless info
      raise ExecutionError.new("#{path} is not a regular file; refusing to rewrite it") unless info.file?
      if info.size > MAX_CONFIG_BYTES
        raise ExecutionError.new("#{path} is larger than #{MAX_CONFIG_BYTES} bytes; refusing to rewrite it")
      end
      File.read(path)
    end
  end
end
