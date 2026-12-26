module Fluxion::CLI
  # What is installed on this host, in the groups a profile declares it in.
  #
  # Read through the runner rather than by shelling out inline, so a spec can
  # describe a machine it is not running on.
  class HostInventory
    QUERY_TIMEOUT = 30.seconds

    # The AUR helpers a profile can name, in order of preference.
    AUR_HELPERS = [PackageManager::Paru, PackageManager::Yay]

    # Flatpak apps of one installation that came from one remote.
    record FlatpakGroup, scope : FlatpakScope, remote : String, apps : Array(String)

    def initialize(@runner : Executor::ShellRunner, @facts : HostFacts)
    end

    # The distribution's own package manager, or nil on a host Fluxion does
    # not recognise.
    def manager : PackageManager?
      @facts.distribution.try(&.package_managers.first)
    end

    # Explicitly installed packages the configured repositories provide.
    #
    # On Arch that is `-Qqen`, not `-Qqe`: the plain explicit list also holds
    # every foreign package — paru, a `-bin` or `-git` build — and `pacman -S`
    # on one of those is "target not found", which failed the whole
    # transaction and sent several hundred packages to be installed one
    # process at a time.
    def native_packages : Array(String)
      distribution = @facts.distribution
      return [] of String unless distribution
      return lines(["pacman", "-Qqen"]) if distribution.arch?
      lines(distribution.installed_query_argv(explicit_only: true))
    end

    # Explicitly installed packages no configured repository provides, which
    # on Arch means the AUR or a local build. Empty everywhere else.
    def foreign_packages : Array(String)
      return [] of String unless @facts.distribution.try(&.arch?)
      lines(["pacman", "-Qqem"])
    end

    # The helper a generated `aur-packages` step should name, or nil when none
    # is installed.
    def aur_helper : PackageManager?
      AUR_HELPERS.find { |helper| @runner.command_exists?(helper.command) }
    end

    # Installed Flatpak apps, grouped by installation and by the remote each
    # came from, because a `flatpak-packages` step installs into exactly one
    # installation from exactly one remote.
    #
    # Asked per scope because the two are separate: an unscoped listing merges
    # them, and the profile written from it installed every application
    # system-wide, including the ones this machine has for one user only.
    def flatpaks : Array(FlatpakGroup)
      FlatpakScope.values.flat_map { |scope| flatpaks(scope) }
    end

    private def flatpaks(scope : FlatpakScope) : Array(FlatpakGroup)
      rows = lines(["flatpak", "list", scope.flag, "--app", "--columns=application,origin"])
      groups = {} of String => Array(String)
      rows.each do |row|
        fields = row.split(/\s+/)
        app = fields[0]?
        next unless app
        (groups[fields[1]? || "flathub"] ||= [] of String) << app
      end
      groups.map { |remote, apps| FlatpakGroup.new(scope, remote, apps.uniq) }.sort_by!(&.remote)
    end

    # Sorted and de-duplicated: the order a package database happens to return
    # is not information, and a sorted list diffs cleanly between two imports.
    # A query that fails yields nothing — `pacman -Qqem` exits 1 on a machine
    # with no foreign packages, which is an answer rather than an error.
    private def lines(argv : Array(String)) : Array(String)
      return [] of String unless @runner.command_exists?(argv.first)
      result = @runner.run(Executor::Command.new(argv, timeout: QUERY_TIMEOUT))
      return [] of String unless result.success?
      result.stdout.lines.map(&.strip).reject(&.empty?).sort!.uniq!
    end
  end

  # Renders a `HostInventory` as a profile that validates and whose dry run is
  # clean on the machine it was read from.
  class ImportDocument
    # Words YAML reads as something other than a string when left bare.
    YAML_KEYWORDS = %w[true false yes no on off null ~ y n]

    def initialize(@name : String, @distribution : Distribution, @release : String?)
      @phases = [] of String
    end

    def empty? : Bool
      @phases.empty?
    end

    # The system packages phase: one step for the distribution's manager and,
    # on Arch, one for the AUR helper.
    def add_packages(inventory : HostInventory) : Nil
      manager = inventory.manager
      native = inventory.native_packages
      return if manager.nil? || native.empty?

      @phases << String.build do |io|
        io << "    - name: packages\n"
        io << "      steps:\n"
        io << "        - name: native-packages\n"
        io << "          kind: " << ProfileDocument.packages_kind(manager) << '\n'
        io << "          spec:\n"
        io << "            packages:\n"
        native.each { |name| io << "              - " << ImportDocument.scalar(name) << '\n' }
        foreign_step(io, inventory.foreign_packages, inventory.aur_helper)
      end
    end

    def add_flatpaks(inventory : HostInventory) : Nil
      groups = inventory.flatpaks
      return if groups.empty?

      @phases << String.build do |io|
        io << "    - name: flatpaks\n"
        io << "      steps:\n"
        # The scope is part of the name only when both installations have
        # apps, so the common machine keeps one short name per remote.
        several = groups.map(&.scope).uniq!.size > 1
        groups.each do |group|
          io << "        - name: flatpaks-" << group.remote.gsub(/[^A-Za-z0-9_-]/, "-")
          io << '-' << group.scope if several
          io << '\n'
          io << "          kind: flatpak-packages\n"
          io << "          spec:\n"
          io << "            remote: " << ImportDocument.scalar(group.remote) << '\n'
          io << "            scope: " << group.scope << '\n'
          io << "            apps:\n"
          group.apps.each { |app| io << "              - " << ImportDocument.scalar(app) << '\n' }
        end
      end
    end

    def to_s(io : IO) : Nil
      io << "# Generated by fluxion import from this host. Review before applying:\n"
      io << "# remove what is machine-specific, transient, or not wanted on the next machine.\n"
      ProfileDocument.header(io, @name, @distribution, @release)
      io << '\n'
      io << "  phases:\n"
      io << @phases.join('\n')
    end

    # Foreign packages go in an `aur-packages` step when there is a helper to
    # install them with, behind the `aur-helper` step that makes sure of it:
    # the profile is for the next machine, which has no helper yet. Without a
    # helper here the steps could not be chosen at all, so the same lines are
    # written commented out with the reason above them — the list is still
    # there to keep, and the profile still applies.
    private def foreign_step(io : IO, foreign : Array(String), helper : PackageManager?) : Nil
      return if foreign.empty?

      io << '\n'
      unless helper
        io << "        # Not in any configured repository — usually the AUR or a local build.\n"
        io << "        # No AUR helper (paru or yay) is installed, so they are listed here rather\n"
        io << "        # than in a step that could not run. Install a helper, then uncomment:\n"
        return aur_packages(io, "# ", PackageManager::Paru, foreign)
      end

      # The helper is itself a foreign package where no repository carries
      # it. It is the helper step's to install — from the package this
      # machine got it from — and cannot be installed by a helper that is
      # not there yet.
      own, others = foreign.partition(&.matches?(/\A#{helper.command}(-bin|-git)?\z/))
      io << "        - name: aur-helper\n"
      io << "          kind: aur-helper\n"
      io << "          spec:\n"
      io << "            helper: " << helper.config_name << '\n'
      own.first?.try { |package| io << "            package: " << package << '\n' }
      return if others.empty?

      io << '\n'
      aur_packages(io, "", helper, others)
    end

    private def aur_packages(io : IO, prefix : String, helper : PackageManager, packages : Array(String)) : Nil
      io << "        " << prefix << "- name: foreign-packages\n"
      io << "        " << prefix << "  kind: aur-packages\n"
      io << "        " << prefix << "  spec:\n"
      io << "        " << prefix << "    packageManager: " << helper.config_name << '\n'
      io << "        " << prefix << "    packages:\n"
      packages.each { |name| io << "        " << prefix << "      - " << ImportDocument.scalar(name) << '\n' }
    end

    # Quoted only when it has to be, so the common case stays readable. A
    # package can be called `yes` or `0`, and YAML would hand the parser a
    # boolean or a number for it.
    def self.scalar(value : String) : String
      plain = value.matches?(/\A[A-Za-z0-9_.+:@-]+\z/) &&
              !YAML_KEYWORDS.includes?(value.downcase) &&
              !value.matches?(/\A[-+.0-9][0-9._xXeE+-]*\z/)
      plain ? value : %("#{value.gsub('\\', "\\\\").gsub('"', "\\\"")}")
    end
  end

  # `fluxion import` — turn what is installed into a profile.
  class ImportCommand < GroupCommand
    def name : String
      "import"
    end

    def summary : String
      "Write a profile describing what this host has installed"
    end

    def subcommands : Array(Command)
      [
        ImportAllCommand.new(@globals, @output, @error_output, @deps),
        ImportPackagesCommand.new(@globals, @output, @error_output, @deps),
        ImportFlatpaksCommand.new(@globals, @output, @error_output, @deps),
      ] of Command
    end
  end

  abstract class ImportSubcommand < Command
    @output_path : String?
    @force = false

    def register(parser : OptionParser) : Nil
      # Accepted and ignored. It used to be required "so the command reads as a
      # deliberate act", but `import` has no other source to read from, so the
      # flag only ever produced the error asking for it.
      parser.on("--from-host", "Read from this host (the default; kept for older scripts)") { }
      parser.on("-o PATH", "--output=PATH",
        "Where to write the profile, or - for stdout [default: ~/.config/fluxion/default.yaml]") do |value|
        @output_path = value
      end
      parser.on("--force", "Overwrite an existing file") { @force = true }
    end

    def usage : String
      "fluxion import #{name} [--output PATH|-] [--force]"
    end

    # What this subcommand puts in the document.
    protected abstract def fill(document : ImportDocument, inventory : HostInventory) : Nil

    # What to say when the host has nothing of the kind.
    protected abstract def nothing_found : String

    protected abstract def profile_name : String

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)

      facts = deps.host_facts
      distribution = facts.distribution
      unless distribution
        # A header naming some other distribution would be a profile for a
        # machine this is not; it used to say Fedora.
        raise Failure.external("Could not recognise this distribution" \
                               "#{facts.distribution_id.try { |id| " (#{id})" }}, so there is nothing to import from")
      end

      document = ImportDocument.new(profile_name, distribution, facts.version)
      fill(document, HostInventory.new(deps.runner, facts))
      raise Failure.external(nothing_found) if document.empty?

      write(document.to_s)
    end

    private def write(content : String) : ExitCode
      output = @output_path || Paths.default_profile
      if output == OutputFile::STDOUT_MARKER
        print content
        return ExitCode::Success
      end

      written = OutputFile.write(output, content, @force)
      puts "#{Style.green(Symbols.success)} Imported profile: #{written}"
      NextSteps.print(@output, written)
      ExitCode::Success
    end
  end

  class ImportAllCommand < ImportSubcommand
    def name : String
      "all"
    end

    def summary : String
      "Import packages and Flatpak apps into one profile"
    end

    protected def profile_name : String
      "imported-host"
    end

    protected def nothing_found : String
      "Found no installed packages or Flatpak apps to import"
    end

    protected def fill(document : ImportDocument, inventory : HostInventory) : Nil
      document.add_packages(inventory)
      document.add_flatpaks(inventory)
    end
  end

  class ImportPackagesCommand < ImportSubcommand
    def name : String
      "packages"
    end

    def summary : String
      "Import the host's explicitly installed packages"
    end

    protected def profile_name : String
      "imported-packages"
    end

    protected def nothing_found : String
      "Found no installed packages: no supported package database answered"
    end

    protected def fill(document : ImportDocument, inventory : HostInventory) : Nil
      document.add_packages(inventory)
    end
  end

  class ImportFlatpaksCommand < ImportSubcommand
    def name : String
      "flatpaks"
    end

    def summary : String
      "Import the host's installed Flatpak apps"
    end

    protected def profile_name : String
      "imported-flatpaks"
    end

    protected def nothing_found : String
      "Found no Flatpak apps: flatpak is not installed, or has no apps installed"
    end

    protected def fill(document : ImportDocument, inventory : HostInventory) : Nil
      document.add_flatpaks(inventory)
    end
  end
end
