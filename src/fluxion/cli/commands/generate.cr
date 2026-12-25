module Fluxion::CLI
  # Writes a file the user asked for, refusing to clobber silently.
  module OutputFile
    # What `--output` means when it is this: write to stdout instead.
    STDOUT_MARKER = "-"

    # Missing parents are created private, because the usual one is
    # `~/.config/fluxion` and a profile can name hosts, users and paths.
    DIRECTORY_MODE = 0o700

    # Writes atomically, and refuses an existing path without `--force`.
    #
    # The symlink check matters: without it, a pre-positioned link would let
    # this write through to somewhere the user never named.
    def self.write(path : String, content : String, force : Bool) : String
      absolute = File.expand_path(path, home: Host.home)

      if File.exists?(absolute) || File.symlink?(absolute)
        unless force
          raise Failure.invalid_input("#{absolute} already exists. Use --force to overwrite it, " \
                                      "or --output to write somewhere else.")
        end
        if File.symlink?(absolute)
          raise Failure.io("Refusing to write through a symbolic link: #{absolute}")
        end
      end

      create_parent(File.dirname(absolute))

      begin
        AtomicFile.write(absolute, content)
      rescue error : ExecutionError
        raise Failure.io(error.message || "Failed to write #{absolute}")
      end

      absolute
    end

    # The documented first command is `fluxion generate`, on a machine where
    # `~/.config/fluxion` does not exist yet. Refusing because the directory is
    # missing made step one of the first run fail.
    private def self.create_parent(directory : String) : Nil
      return if Dir.exists?(directory)
      Dir.mkdir_p(directory, DIRECTORY_MODE)
    rescue error : File::Error
      raise Failure.io("Cannot create #{directory}: #{error.message}")
    end
  end

  # The parts of a WorkstationProfile every generator emits the same way.
  #
  # Shared rather than duplicated per command because the header is what makes
  # the output loadable at all: a fragment without it is refused before the
  # parser looks at anything else, so a generator that got it wrong would
  # produce a file nobody can validate.
  module ProfileDocument
    extend self

    # Flathub's own descriptor, pinned: a remote is trusted with every
    # application installed from it. The same pin the shipped examples carry.
    FLATHUB_URL    = "https://flathub.org/repo/flathub.flatpakrepo"
    FLATHUB_SHA256 = "3371dd250e61d9e1633630073fefda153cd4426f72f4afa0c3373ae2e8fea03a"

    # `spec.sources` with Flathub in it, for a profile that installs from
    # there. A step naming `remote: flathub` does not add the remote, and on
    # a machine that has none the install fails.
    def flathub_source(io : IO) : Nil
      io << "  sources:\n"
      io << "    # Added just before the first step that uses flatpak.\n"
      io << "    flatpak:\n"
      io << "      - name: flathub\n"
      io << "        kind: flatpak-remote\n"
      io << "        spec:\n"
      io << "          remote: flathub\n"
      io << "          url: " << FLATHUB_URL << '\n'
      io << "          scope: system\n"
      io << "          checksum:\n"
      io << "            algorithm: sha256\n"
      io << "            value: " << FLATHUB_SHA256 << '\n'
    end

    # Writes everything above `spec.phases`, leaving the caller to append its
    # own phases indented two spaces under `spec:`.
    def header(io : IO, name : String, distribution : Distribution, release : String?) : Nil
      io << "apiVersion: " << Config::Manifest::SUPPORTED_API_VERSION << '\n'
      io << "kind: " << Config::Manifest::SUPPORTED_KIND << '\n'
      io << "metadata:\n"
      io << "  name: " << name << '\n'
      io << "spec:\n"
      io << "  target:\n"
      io << "    os:\n"
      io << "      distribution: " << distribution.config_name << '\n'
      # Arch and its derivatives are rolling: whatever `VERSION_ID` an image
      # happens to carry is a build date, not a release a profile can target.
      return if distribution.arch?
      release.try { |value| io << "      release: \"" << value << "\"\n" }
    end

    # The step kind that installs with this manager, read from the same table
    # `validate` checks against so a generated profile can never name a kind
    # the parser would reject.
    def packages_kind(manager : PackageManager) : String
      kind = Config::PlanKinds::ALL.find { |candidate| candidate.package_manager == manager }
      raise Failure.configuration("No step kind installs with #{manager}") unless kind
      kind.id
    end
  end

  # What to run after a profile has been written, spelled so each line can be
  # pasted as it is.
  module NextSteps
    def self.print(io : IO, written : String) : Nil
      # The default profile is found without `-c`, so the flag is left off
      # where it would only be noise.
      flag = written == Paths.default_profile ? "" : " -c #{written}"
      io.puts Style.dim("Review it, then:")
      io.puts Style.dim("  fluxion validate#{flag}   # would it run at all?")
      io.puts Style.dim("  fluxion dry-run#{flag}    # what would it do?")
      io.puts Style.dim("  fluxion apply#{flag}      # do it")
    end
  end

  # `fluxion generate` — a starter profile for this machine.
  #
  # Deliberately free of personal defaults: it produces something to read and
  # edit, not something to run unexamined.
  class GenerateCommand < Command
    def name : String
      "generate"
    end

    def summary : String
      "Generate a starter profile"
    end

    def usage : String
      "fluxion generate [--output PATH|-] [--name NAME] [--os auto|fedora|arch|opensuse|debian] [--preset minimal|developer|desktop]"
    end

    PRESETS = %w[minimal developer desktop]

    @os = "auto"
    @preset = "minimal"
    @profile_name = "starter"
    @output_path : String?
    @force = false

    def register(parser : OptionParser) : Nil
      parser.on("--os=NAME", "Target OS: auto, fedora, arch, opensuse, debian") { |value| @os = value }
      parser.on("--preset=NAME", "Preset: #{PRESETS.join(", ")}") { |value| @preset = value }
      parser.on("--name=NAME", "The new profile's metadata.name [default: starter]") { |value| @profile_name = value }
      # Everywhere else `--profile` names the state of a profile that exists.
      # Here it named the one being written; kept so that scripts still work.
      parser.on("--profile=NAME", "Deprecated: use --name") { |value| @profile_name = value }
      parser.on("-o PATH", "--output=PATH",
        "Where to write the profile, or - for stdout [default: ~/.config/fluxion/default.yaml]") do |value|
        @output_path = value
      end
      parser.on("--force", "Overwrite an existing file") { @force = true }
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)

      unless PRESETS.includes?(@preset)
        raise Failure.invalid_input("Unsupported preset '#{@preset}'. Expected one of: #{PRESETS.join(", ")}")
      end

      content = render(resolve_distribution)
      output = @output_path || Paths.default_profile
      if output == OutputFile::STDOUT_MARKER
        print content
        return ExitCode::Success
      end

      written = OutputFile.write(output, content, @force)
      puts "#{Style.green(Symbols.success)} Generated profile: #{written}"
      NextSteps.print(@output, written)
      ExitCode::Success
    end

    private def resolve_distribution : Distribution
      if @os == "auto"
        detected = deps.host_facts.distribution
        raise Failure.configuration(
          "Could not detect the distribution; pass --os explicitly") unless detected
        return detected
      end

      parsed = Distribution.from_config?(@os)
      raise Failure.configuration("Unsupported generator OS: #{@os}") unless parsed
      parsed
    end

    private def render(distribution : Distribution) : String
      manager = distribution.package_managers.first

      String.build do |io|
        io << "# Generated by fluxion generate. Review before applying.\n"
        ProfileDocument.header(io, @profile_name, distribution, deps.host_facts.version)
        ProfileDocument.flathub_source(io) if @preset == "desktop"
        io << '\n'
        io << "  phases:\n"
        io << "    - name: base\n"
        io << "      steps:\n"
        io << "        - name: core-tools\n"
        io << "          kind: " << ProfileDocument.packages_kind(manager) << '\n'
        io << "          spec:\n"
        io << "            packages:\n"
        packages(distribution).each { |package| io << "              - " << package << '\n' }

        if @preset == "developer" || @preset == "desktop"
          io << '\n'
          io << "        - name: git-identity\n"
          io << "          kind: git-config\n"
          io << "          spec:\n"
          io << "            scope: global\n"
          io << "            entries:\n"
          io << "              init.defaultBranch: main\n"
          io << "              pull.rebase: \"true\"\n"
        end

        if @preset == "desktop"
          io << '\n'
          io << "    - name: desktop\n"
          io << "      dependsOn: [base]\n"
          io << "      steps:\n"
          io << "        - name: desktop-apps\n"
          io << "          kind: flatpak-packages\n"
          io << "          spec:\n"
          io << "            remote: flathub\n"
          io << "            scope: system\n"
          io << "            apps:\n"
          io << "              - org.mozilla.firefox\n"
        end
      end
    end

    # Names that exist in every distribution's repositories, so a generated
    # profile validates and applies without editing.
    private def packages(distribution : Distribution) : Array(String)
      common = %w[git curl jq]
      return common if @preset == "minimal"

      tools = case distribution
              in .fedora?           then %w[ripgrep fd-find neovim zsh]
              in .arch?             then %w[ripgrep fd neovim zsh]
              in .open_suse?        then %w[ripgrep fd neovim zsh]
              in .debian?, .ubuntu? then %w[ripgrep fd-find neovim zsh]
              end
      # The desktop phase installs with flatpak, which a fresh Arch or Debian
      # does not have; the package carries that name everywhere.
      tools << "flatpak" if @preset == "desktop"
      common + tools
    end
  end
end
