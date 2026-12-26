module Fluxion::Executor
  # The environment a step leaves behind for the steps after it.
  #
  # `rustup` installs cargo into `~/.cargo/bin` and tells the user to open a
  # new shell. A bootstrap run cannot: the very next step is usually
  # `cargo-binstall`, and it used to fail with "cargo is not on PATH" on every
  # fresh machine, succeeding only on a second run after a re-login.
  #
  # Fluxion's own process environment is what is changed, the way a shell
  # script's is by `source ~/.cargo/env`. Every child inherits it, and so does
  # every `PATH` lookup — `Host.resolve_command`, the `when` guards, the
  # probes — without any of them having to be handed a second copy of the
  # truth. A side table consulted by the runner alone was the obvious design
  # and the wrong one: `status` would have found cargo while a `when:
  # commandExists` guard, asking `Host`, did not.
  #
  # Three sources, applied by `refresh` before and after every command:
  #
  # * well-known per-user directories, once they exist — and `~/.local/bin`
  #   from the start;
  # * directories and variables a step declares under `exports:`;
  # * files a step asks to have sourced (`exports.files`,
  #   `postInstallEnvSource`), once they exist and whenever they change.
  #
  # Nothing here reaches a `sudo` command: sudo resets the environment, and a
  # per-user bin directory has no business on root's PATH.
  module RunEnvironment
    extend self

    SOURCE_TIMEOUT = 10.seconds

    # Shell bookkeeping that differs between any two shells and says nothing
    # about what the sourced file exported.
    VOLATILE = Set{"_", "SHLVL", "PWD", "OLDPWD", "BASHOPTS", "SHELLOPTS", "BASH_EXECUTION_STRING"}

    @@directories = [] of String
    @@files = {} of String => Array(Time?)?

    # Where the common per-user installers put executables, in the order a
    # login shell would end up with them. Resolved on every call because the
    # variables that move them (`CARGO_HOME`, `GOPATH`, ...) may themselves be
    # exported mid-run.
    def well_known_directories(home : String = Host.home) : Array(String)
      directories = [
        File.join(ENV["CARGO_HOME"]?.presence || File.join(home, ".cargo"), "bin"),
        File.join(home, ".local", "bin"),
        ENV["GOBIN"]?.presence || File.join(ENV["GOPATH"]?.presence || File.join(home, "go"), "bin"),
        File.join(home, ".juliaup", "bin"),
        ENV["PNPM_HOME"]?.presence || File.join(home, ".local", "share", "pnpm"),
        File.join(ENV["PYENV_ROOT"]?.presence || File.join(home, ".pyenv"), "bin"),
        File.join(ENV["PYENV_ROOT"]?.presence || File.join(home, ".pyenv"), "shims"),
        File.join(home, ".bun", "bin"),
        File.join(home, ".deno", "bin"),
      ]
      directories.concat(sdkman_candidates(home))
    end

    # SDKMAN links each candidate's default version at `current`; its init
    # script puts every one of those on PATH, and so does this.
    private def sdkman_candidates(home : String) : Array(String)
      root = ENV["SDKMAN_DIR"]?.presence || File.join(home, ".sdkman")
      Dir.glob(File.join(root, "candidates", "*", "current", "bin")).sort!
    end

    # Registers what every step of the profile exports.
    #
    # All of it up front rather than as each step finishes: a step that is
    # skipped because its work is already done never reaches its executor, and
    # the steps after it need its tool all the same. A declared directory that
    # does not exist yet is simply not on PATH until it does.
    #
    # `sourcing: false` registers the files without running them yet: they
    # are sourced when the first command is run or looked up through
    # `SystemShellRunner`, and so never by a command that asks the host
    # nothing. Sourcing a file runs it, and `fluxion validate` on a profile
    # somebody sent used to run whatever file that profile named.
    def declare(profile : Profile, sourcing : Bool = true) : Nil
      profile.steps.each do |step|
        exporter = step.as?(ExportsEnvironment)
        declare(exporter.exports) if exporter
      end
      sourcing ? refresh : extend_path
    end

    def declare(exports : StepExports) : Nil
      exports.variables.each { |name, value| ENV[name] = value }
      exports.path.each { |directory| @@directories << directory unless @@directories.includes?(directory) }
      exports.files.each { |file| @@files[file] = nil unless @@files.has_key?(file) }
    end

    # Brings `ENV` up to date with what is on disk now. Cheap enough to call
    # around every command: a few dozen `stat`s, and a shell only when a
    # declared file appeared or changed.
    def refresh : Nil
      source_changed_files
      extend_path
    end

    private def extend_path : Nil
      prepend_to_path((@@directories + well_known_directories).select { |directory| on_path?(directory) })
    end

    # A directory that is not there yet is left off, with one exception.
    # `~/.local/bin` is where an installer is told to put a tool when it is
    # not to ask for root, and some check that the directory is on PATH
    # before they create it: dotenvx refuses to install otherwise. Waiting
    # for it to exist made that installer fail on a new machine and succeed
    # on the second run, which is the failure this module is here to end.
    private def on_path?(directory : String) : Bool
      Dir.exists?(directory) || directory == user_bin
    end

    private def user_bin : String
      File.join(Host.home, ".local", "bin")
    end

    # Entries already on PATH keep their place: the user ordered those.
    private def prepend_to_path(directories : Array(String)) : Nil
      current = (ENV["PATH"]? || "").split(Process::PATH_DELIMITER).reject(&.empty?)
      missing = directories.uniq.reject { |directory| current.includes?(directory) }
      return if missing.empty?

      ENV["PATH"] = (missing + current).join(Process::PATH_DELIMITER)
    end

    private def source_changed_files : Nil
      @@files.each do |file, sourced_at|
        next unless File.file?(file)
        seen = stamp(file)
        next if seen == sourced_at

        @@files[file] = seen
        merge(exported_by(file))
      end
    end

    # What a sourced file's answer depends on, as modification times: the
    # file, and for nvm the places that say which Node is the default.
    #
    # `nvm.sh` never changes when `nvm install` runs, so a profile that
    # installed nvm and then Node had no `node` or `npm` for the steps after
    # it until the next run. What does change is `alias/default` and the
    # directory of installed versions beside it.
    private def stamp(file : String) : Array(Time?)
      ([file] + companions(file)).map { |path| File.info?(path).try(&.modification_time) }
    end

    private def companions(file : String) : Array(String)
      return [] of String unless File.basename(file) == "nvm.sh"

      root = File.dirname(file)
      [File.join(root, "alias"), File.join(root, "alias", "default"), File.join(root, "versions", "node")]
    end

    # What the environment looks like to a shell that has sourced `file`.
    #
    # `set -a` because most of these files assign without exporting and rely
    # on the interactive shell that sources them; `env -0` because a value may
    # contain a newline. An empty answer — the file failed, or hung — changes
    # nothing rather than failing the run: the step that needed the tool will
    # say so itself, in terms the user can act on.
    def exported_by(file : String) : Hash(String, String)
      # The file's path is taken off the positional parameters before it is
      # sourced: a sourced file sees its caller's, and one that looks at `$1`
      # — `sdkman-init.sh` does — would have found its own path there.
      script = %(file=$1; shift; set -a; . "$file" >/dev/null 2>&1 || exit 97; unset file; env -0)
      process = Process.new(sourcing_shell, ["-c", script, "fluxion-env", file],
        input: Process::Redirect::Close, output: Process::Redirect::Pipe, error: Process::Redirect::Close)
      watchdog = spawn_watchdog(process)
      output = process.output.gets_to_end
      status = process.wait
      watchdog.send(nil)
      return {} of String => String unless status.success?

      parse(output)
    rescue IO::Error | File::Error | RuntimeError
      {} of String => String
    end

    # bash, because that is what these files are written for — `nvm.sh` and
    # `sdkman-init.sh` do not survive a strict POSIX shell. `sh` only where
    # there is no bash at all, which is still right for a file of plain
    # assignments such as `~/.cargo/env`.
    private def sourcing_shell : String
      Host.resolve_command("bash") || "/bin/sh"
    end

    # Kills a sourced file that never returns, so a broken rc file cannot hang
    # the run before it has started.
    private def spawn_watchdog(process : Process) : Channel(Nil)
      done = Channel(Nil).new(1)
      spawn do
        select
        when done.receive
        when timeout(SOURCE_TIMEOUT)
          process.signal(Signal::KILL) rescue nil
          done.receive
        end
      end
      done
    end

    private def parse(output : String) : Hash(String, String)
      variables = {} of String => String
      output.split('\0').each do |entry|
        name, separator, value = entry.partition('=')
        next if separator.empty? || !ShellEnvironmentVariable.portable_name?(name)
        variables[name] = value
      end
      variables
    end

    private def merge(variables : Hash(String, String)) : Nil
      variables.each do |name, value|
        next if VOLATILE.includes?(name) || name.starts_with?("BASH_FUNC_")
        ENV[name] = value unless ENV[name]? == value
      end
    end

    # Forgets every declaration. For specs: the registrations are process-wide
    # on purpose, and one example's profile must not leak into the next.
    def reset : Nil
      @@directories.clear
      @@files.clear
    end
  end
end
