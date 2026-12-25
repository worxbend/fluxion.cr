module Fluxion::Executor
  # The packages an AUR package needs before makepkg will build it, read from
  # the `.SRCINFO` every AUR repository carries.
  #
  # makepkg can install them itself (`--syncdeps`), but it does so by calling
  # sudo on its own, with a prompt Fluxion cannot answer. Reading them here
  # lets the install go through the same non-interactive sudo as every other
  # privileged command, and leaves makepkg with nothing to escalate for.
  module SrcInfo
    ARCHITECTURE = {% if flag?(:aarch64) %} "aarch64" {% else %} "x86_64" {% end %}

    FIELD = /\A\s*(?:make|check)?depends(?:_(\w+))?\s*=\s*(\S+)\s*\z/

    def self.dependencies(text : String) : Array(String)
      found = [] of String
      text.each_line do |line|
        match = FIELD.match(line)
        next unless match
        next unless match[1]?.nil? || match[1] == ARCHITECTURE
        found << match[2]
      end
      found.uniq
    end
  end

  # `aur-helper` — install paru or yay if it is not there.
  #
  # Three cases, cheapest first:
  #
  # 1. The helper is on PATH: nothing to do.
  # 2. A configured pacman repository carries it — CachyOS's does, and a
  #    third-party repository the user added may: `pacman -S`.
  # 3. Otherwise it is built from the AUR the way the Arch wiki describes,
  #    with makepkg — as the invoking user, never as root, which makepkg
  #    refuses anyway. Only the two pacman calls around the build are
  #    privileged.
  class AurHelperExecutor < StepExecutor
    PACMAN_TIMEOUT = 10.minutes
    CLONE_TIMEOUT  = 5.minutes

    # What makepkg needs to exist at all, and git to fetch the package.
    BUILD_TOOLS = ["base-devel", "git"]

    # A package file makepkg wrote. Not `*.pkg.tar*`: with `sign` in BUILDENV
    # makepkg leaves a detached `.sig` beside each one, and `pacman -U` given
    # the signature as a package fails with "unrecognized archive format".
    PACKAGE_FILE = /\.pkg\.tar(\.\w+)?\z/

    def initialize(@upgrades : PacmanUpgrades = PacmanUpgrades.new)
    end

    def supports?(step : Step) : Bool
      step.is_a?(AurHelperStep)
    end

    # A description, not the argv: which of the three cases applies is only
    # known by asking the host, and a preview does not.
    def commands(step : Step, item : StepItem) : Array(Command)
      helper = step.as(AurHelperStep)
      [Command.new(["ensure", helper.command, "is", "installed:", "pacman", "-S", "--needed", helper.command,
                    "if", "a", "repository", "has", "it,", "otherwise", "makepkg", helper.clone_url])]
    end

    def execute(step : Step, item : StepItem, runner : ShellRunner, &sink : String ->) : StepResult
      helper = step.as(AurHelperStep)
      started = Time.instant

      if runner.command_exists?(helper.command)
        sink.call("#{helper.command} is already installed")
        return StepResult::Success.new(item.key, Time.instant - started)
      end

      output = ->(line : String) { sink.call(line) }
      failed = in_repository?(runner, helper) ? install_from_repository(helper, runner, output) : build_from_aur(helper, runner, output)
      return StepResult::Failure.new(item.key, failed[:message], failed[:exit_code], Time.instant - started) if failed

      StepResult::Success.new(item.key, Time.instant - started)
    rescue error : Error | File::Error
      failure(item, error)
    end

    private alias Failed = NamedTuple(message: String, exit_code: Int32)

    # `pacman -Si` reads the sync databases already on disk: no network, no
    # privilege, and exit 1 when no repository has a package of that name.
    private def in_repository?(runner : ShellRunner, helper : AurHelperStep) : Bool
      runner.run(Command.new(["pacman", "-Si", helper.command], timeout: PROBE_TIMEOUT)).success?
    end

    private def install_from_repository(helper : AurHelperStep, runner : ShellRunner,
                                        output : Proc(String, Nil)) : Failed?
      output.call("#{helper.command} is in a pacman repository; installing it from there")
      pacman_install(runner, [helper.command], output)
    end

    private def build_from_aur(helper : AurHelperStep, runner : ShellRunner,
                               output : Proc(String, Nil)) : Failed?
      output.call("no pacman repository has #{helper.command}; building #{helper.package} from the AUR")

      with_build_directory do |workspace|
        clone = File.join(workspace, helper.package)
        built = File.join(workspace, "packages")
        Dir.mkdir_p(built)

        pacman_install(runner, BUILD_TOOLS, output) ||
          fetch(helper, clone, runner, output) ||
          install_dependencies(clone, runner, output) ||
          run(runner, makepkg(clone, built, helper.timeout), output) ||
          install_built(built, runner, output)
      end
    end

    # A scratch directory under the user's cache, removed afterwards. Not
    # /tmp: that is a tmpfs on Arch, and a source build — `package: paru`
    # compiles Rust — would hold its gigabyte of objects in memory.
    private def with_build_directory(& : String -> T) : T forall T
      root = File.join(Paths.cache_root, "aur-helper")
      Dir.mkdir_p(root)
      directory = File.tempname("build", nil, dir: root)
      Dir.mkdir_p(directory, 0o700)
      begin
        yield directory
      ensure
        FileUtils.rm_rf(directory) rescue nil
      end
    end

    private def fetch(helper : AurHelperStep, clone : String, runner : ShellRunner,
                      output : Proc(String, Nil)) : Failed?
      failed = run(runner, Command.new(["git", "clone", "--quiet", helper.clone_url, clone], timeout: CLONE_TIMEOUT), output)
      return failed if failed

      # The AUR answers a clone of a package that does not exist with an empty
      # repository rather than an error.
      unless File.exists?(File.join(clone, "PKGBUILD"))
        return {message: "#{helper.clone_url} holds no PKGBUILD; is #{helper.package} an AUR package?", exit_code: 1}
      end

      commit = helper.commit
      return unless commit
      run(runner, Command.new(["git", "-C", clone, "checkout", "--quiet", "--detach", commit], timeout: CLONE_TIMEOUT), output)
    end

    # `pacman -T` prints the dependencies that are not satisfied — it knows
    # about versions and provides — and only those are installed, as
    # dependencies, so removing the helper later can take them along.
    private def install_dependencies(clone : String, runner : ShellRunner, output : Proc(String, Nil)) : Failed?
      srcinfo = File.join(clone, ".SRCINFO")
      declared = File.exists?(srcinfo) ? SrcInfo.dependencies(File.read(srcinfo)) : [] of String
      return if declared.empty?

      missing = runner.run(Command.new(["pacman", "-T"] + declared, timeout: PROBE_TIMEOUT)).stdout.split
      return if missing.empty?

      pacman_install(runner, ["--asdeps"] + missing, output)
    end

    # No `--syncdeps` and no `--install`: both make makepkg call sudo itself.
    # PKGDEST says where the package lands, so it does not have to be guessed
    # from the user's makepkg.conf.
    private def makepkg(clone : String, built : String, timeout : Time::Span) : Command
      Command.new(["makepkg", "--noconfirm"], env: {"PKGDEST" => built}, working_dir: clone, timeout: timeout)
    end

    # A makepkg.conf with `debug` in OPTIONS also produces `<name>-debug`,
    # which nobody asked to have installed.
    private def install_built(built : String, runner : ShellRunner, output : Proc(String, Nil)) : Failed?
      packages = Dir.children(built).select { |name| PACKAGE_FILE.matches?(name) && !name.includes?("-debug-") }
        .map { |name| File.join(built, name) }.sort!
      return {message: "makepkg produced no package in #{built}", exit_code: 1} if packages.empty?

      run(runner, Command.new(["sudo", "pacman", "-U", "--needed", "--noconfirm"] + packages,
        timeout: PACMAN_TIMEOUT), output)
    end

    # `pacman -S` for what the helper or its build needs, on the same terms as
    # a `pacman-packages` step: not at all while a failed system upgrade
    # stands, and retried as refresh + upgrade + install when the databases
    # on disk name files the mirrors no longer have. `aur-helper` is often a
    # profile's first step, on a machine last synchronised days ago.
    private def pacman_install(runner : ShellRunner, arguments : Array(String), output : Proc(String, Nil)) : Failed?
      if refusal = @upgrades.refusal(runner)
        return {message: refusal, exit_code: 1}
      end

      command = Command.new(PackageActionTable::PACMAN_INSTALL + arguments, timeout: PACMAN_TIMEOUT)
      result = runner.run(command) { |line| output.call(line) }
      if !command.success?(result.exit_code) && PackagesExecutor.stale_sync?(result)
        output.call(PackagesExecutor::STALE_SYNC_NOTICE)
        command, result = @upgrades.run(runner, SystemUpdateStep::DEFAULT_TIMEOUT, ["--needed"] + arguments) do |line|
          output.call(line)
        end
      end
      return if command.success?(result.exit_code)

      {message: "#{command.preview.join(' ')} exited #{result.exit_code}: #{result.detail}", exit_code: result.exit_code}
    end

    # nil when the command succeeded, so the stages above chain with `||` and
    # stop at the first that did not.
    private def run(runner : ShellRunner, command : Command, output : Proc(String, Nil)) : Failed?
      result = runner.run(command) { |line| output.call(line) }
      return if command.success?(result.exit_code)

      {message: "#{command.preview.join(' ')} exited #{result.exit_code}: #{result.detail}", exit_code: result.exit_code}
    end
  end
end
