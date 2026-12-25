module Fluxion
  # The pre-install actions each manager accepts, mapped to the argv prefix
  # that runs them and the exit codes that count as success.
  #
  # A module rather than constants on `PackageManager` itself, because Crystal
  # reads an uppercase assignment inside an `enum` body as a member and rejects
  # a value that is not an integer. `PackageManager#action_table` is what the
  # rest of the codebase asks; nothing outside this file names these tables.
  module PackageActionTable
    OK        = Set{0}
    OK_OR_100 = Set{0, 100}

    # Refresh and upgrade are one verb on Arch. `-Sy` on its own leaves the
    # next `pacman -S` installing against databases newer than the system —
    # the partial upgrade pacman does not support — so no table here spells
    # it without the `u`. The one place that does is `system-update`, which
    # refreshes the keyrings first and upgrades in the very next command.
    PACMAN_SYU     = ["sudo", "pacman", "-Syu", "--noconfirm"]
    ZYPPER_COMMAND = ["sudo", "zypper", "--non-interactive"]

    # `--needed` makes the install a statement of the end state rather than
    # an instruction: a package that is already current is left alone instead
    # of being reinstalled with all its hooks. It is also what makes a group
    # or a wrongly probed name cost nothing on a second run.
    PACMAN_INSTALL = ["sudo", "pacman", "-S", "--needed", "--noconfirm"]

    # One table per manager, below. Declaration order inside each is the order
    # `fluxion kinds` prints the actions in, so the keys are listed the way
    # they should read.

    NO_ACTIONS = {} of String => {Array(String), Set(Int32)}

    APT_ACTIONS = {
      "update"       => {["sudo", "apt-get", "update"], OK},
      "upgrade"      => {["sudo", "apt-get", "upgrade", "-y"], OK},
      "dist-upgrade" => {["sudo", "apt-get", "dist-upgrade", "-y"], OK},
    }

    DNF_ACTIONS = {
      "check-update" => {["sudo", "dnf", "check-update"], OK_OR_100},
      "upgrade"      => {["sudo", "dnf", "upgrade", "-y"], OK},
      "swap"         => {["sudo", "dnf", "swap", "-y"], OK},
      "groupupdate"  => {["sudo", "dnf", "groupupdate", "-y"], OK},
      "group-update" => {["sudo", "dnf", "groupupdate", "-y"], OK},
    }

    PACMAN_ACTIONS = {
      "sync-upgrade" => {PACMAN_SYU, OK},
      "syu"          => {PACMAN_SYU, OK},
      "upgrade"      => {PACMAN_SYU, OK},
    }

    ZYPPER_ACTIONS = {
      "refresh"  => {ZYPPER_COMMAND + ["refresh"], OK},
      "update"   => {ZYPPER_COMMAND + ["update", "-y"], OK},
      "dup"      => {ZYPPER_COMMAND + ["dup", "-y"], OK},
      "dup-from" => {ZYPPER_COMMAND + ["dup", "-y", "--from"], OK},
    }
  end

  # How each AUR helper is told to install without asking anything.
  #
  # Every flag was checked against paru 2.2 and yay 13.1 in a container; the
  # scenarios under e2e/scenarios/aur-* run exactly these.
  #
  # * `--needed` — without it a helper rebuilds and reinstalls a package that
  #   is already current, on every run.
  # * `--noconfirm` answers pacman's and the helper's own yes/no prompts.
  # * The PKGBUILD review is skipped (`--skipreview`, yay's `--answer*`).
  #   Fluxion runs unattended with stdin closed, so nobody could read a diff
  #   there; listing a package under `aur-packages` is the review decision.
  #   The yay answers are spelt out because yay remembers the last ones in its
  #   own config file, and a saved "show all diffs" would otherwise apply.
  # * `--sudoflags -n` makes the helper's own `sudo pacman` calls
  #   non-interactive, like every other privileged command Fluxion runs. A
  #   helper escalates by itself, after the build; without `-n`, a credential
  #   that expired meanwhile makes sudo ask on the terminal — from a background
  #   process, which the kernel stops rather than lets read. The run then
  #   hangs until its timeout instead of failing with "a password is required".
  # * `--sudoloop` (paru) keeps the credential alive during the build and
  #   checks it before the build starts. yay's loop ignores `--sudoflags` and
  #   prompts, so yay gets none and relies on the run's own sudo session.
  module AurInstallArgv
    PARU = ["paru", "-S", "--needed", "--noconfirm", "--skipreview", "--sudoloop", "--sudoflags", "-n"]
    YAY  = ["yay", "-S", "--needed", "--noconfirm",
            "--answerclean", "None", "--answerdiff", "None", "--answeredit", "None",
            "--sudoflags", "-n"]
  end

  # Every package manager Fluxion can drive.
  #
  # Flatpak and Cargo sit alongside the system managers because profiles select
  # them by the same `packageManager` field, even though neither can perform a
  # system update — see `#supports_system_update?`.
  enum PackageManager
    Dnf
    Pacman
    Paru
    Yay
    Apt
    Flatpak
    Zypper
    Cargo

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "dnf"     then Dnf
      when "pacman"  then Pacman
      when "paru"    then Paru
      when "yay"     then Yay
      when "apt"     then Apt
      when "flatpak" then Flatpak
      when "zypper"  then Zypper
      when "cargo"   then Cargo
      end
    end

    def config_name : String
      to_s.downcase
    end

    # `system-update` needs a manager that owns the whole system's packages.
    # Cargo and Flatpak each own a slice of it, so "upgrade everything" has no
    # meaning for them and the profile is asking for something impossible.
    def supports_system_update? : Bool
      !(cargo? || flatpak?)
    end

    # AUR helpers refuse to run as root and escalate themselves for the pacman
    # steps that need it, so Fluxion must not wrap them in sudo.
    def aur? : Bool
      paru? || yay?
    end

    # Argv that installs one package.
    #
    # A leading "sudo" is a marker, not the final command: the shell runner
    # rewrites it into a non-interactive invocation with a trust-resolved
    # target before anything is spawned.
    def install_argv(package : String) : Array(String)
      install_argv([package])
    end

    # Argv that installs several packages in one transaction. Only meaningful
    # for a manager that `#batches?`; the per-package form above is this with
    # a list of one.
    def install_argv(packages : Array(String)) : Array(String)
      prefix = case self
               in .apt?     then ["sudo", "apt-get", "install", "-y"]
               in .dnf?     then ["sudo", "dnf", "install", "-y"]
               in .pacman?  then PackageActionTable::PACMAN_INSTALL
               in .paru?    then AurInstallArgv::PARU
               in .yay?     then AurInstallArgv::YAY
               in .zypper?  then ["sudo", "zypper", "install", "-y"]
               in .cargo?   then ["cargo", "install", "--locked"]
               in .flatpak? then ["flatpak", "install", "-y"]
               end
      prefix + packages
    end

    # Argv that refreshes the sync databases, upgrades the system and
    # installs `packages`, all in one pacman transaction.
    #
    # What an install falls back to when the databases on disk name package
    # files the mirrors have already replaced. Refreshing alone and then
    # installing would be a partial upgrade; this is the form Arch supports.
    def sync_install_argv(packages : Array(String)) : Array(String)
      raise ExecutionError.new("#{config_name} has no refresh-and-install form") unless pacman?
      PackageActionTable::PACMAN_SYU + ["--needed"] + packages
    end

    # Whether a package list is worth installing in one process.
    #
    # The system managers pay a large fixed cost per transaction — dnf and
    # zypper load repository metadata, and every dpkg run on Debian and Ubuntu
    # fires the man-db, desktop and icon triggers and update-notifier's
    # `apt-check` — so a list installed one package at a time costs that once
    # per package. Cargo builds each crate on its own anyway and stops at the
    # first that fails to compile, and flatpak apps are independent downloads,
    # so neither has anything to gain.
    def batches? : Bool
      !(cargo? || flatpak?)
    end

    # The pre-install actions this manager has, keyed by verb.
    #
    # An exhaustive `case`, like the sibling argv methods, so that adding a
    # ninth manager is a compile error here rather than a manager that quietly
    # accepts no actions at all.
    def action_table : Hash(String, {Array(String), Set(Int32)})
      case self
      in .apt?                   then PackageActionTable::APT_ACTIONS
      in .dnf?                   then PackageActionTable::DNF_ACTIONS
      in .pacman?, .paru?, .yay? then PackageActionTable::PACMAN_ACTIONS
      in .zypper?                then PackageActionTable::ZYPPER_ACTIONS
      in .cargo?, .flatpak?      then PackageActionTable::NO_ACTIONS
      end
    end

    def supports_action?(action : String) : Bool
      action_table.has_key?(action.strip.downcase)
    end

    # In declaration order, which is the order `fluxion kinds` prints.
    def supported_actions : Array(String)
      action_table.keys
    end

    # Argv for a pre-install action such as a metadata refresh, plus the exit
    # codes that count as success. `dnf check-update` exits 100 when updates
    # are available, which is the answer to the question, not a failure.
    def action_argv(action : PackageAction) : {Array(String), Set(Int32)}
      entry = action_table[action.action]?
      raise unsupported(action) unless entry
      prefix, ok = entry
      {prefix + action.args, ok}
    end

    # Argv that reports whether a package is already installed, without
    # touching the network.
    #
    # The dpkg-query format separates its fields with `|` rather than a tab.
    # The runner turns every control character in captured output into a
    # space, so a tab reached the probe as a space and no package ever read as
    # installed. `|` cannot occur in either field — a Debian version is limited
    # to alphanumerics and `.+-~:` — and survives sanitizing untouched. The
    # trailing newline (an escape dpkg-query expands itself) keeps a multi-arch
    # package, reported once per architecture, from running into one line.
    def query_argv(package : String) : Array(String)
      case self
      in .dnf?, .zypper?         then ["rpm", "-q", package]
      in .pacman?, .paru?, .yay? then ["pacman", "-Q", PackageManager.pacman_local_name(package)]
      in .apt?                   then ["dpkg-query", "-W", "-f=${Status}|${Version}\\n", package]
      in .flatpak?               then ["flatpak", "list", "--columns=application"]
      in .cargo?                 then ["cargo", "install", "--list"]
      end
    end

    # The name pacman's local database knows a package entry by.
    #
    # A profile may pin an entry to a repository (`extra/git`), which
    # `pacman -S` understands and `pacman -Q` does not: the local database
    # records what is installed, not where it came from.
    def self.pacman_local_name(package : String) : String
      package.partition('/')[2].presence || package
    end

    # Argv that lists the members of a pacman package group, one per line.
    # Exits 1 when the sync databases know no group by that name.
    def self.pacman_group_argv(group : String) : Array(String)
      ["pacman", "-Sgq", group]
    end

    # Argv that prints which of `packages` are not installed, and exits
    # non-zero when any is not.
    def self.pacman_satisfied_argv(packages : Array(String)) : Array(String)
      ["pacman", "-T"] + packages
    end

    # The executable `doctor` checks for on PATH.
    def command : String
      case self
      in .dnf?     then "dnf"
      in .pacman?  then "pacman"
      in .paru?    then "paru"
      in .yay?     then "yay"
      in .apt?     then "apt-get"
      in .flatpak? then "flatpak"
      in .zypper?  then "zypper"
      in .cargo?   then "cargo"
      end
    end

    def to_s(io : IO) : Nil
      io << config_name
    end

    private def unsupported(action : PackageAction) : ExecutionError
      ExecutionError.new("Unsupported #{config_name} action: #{action.action}")
    end
  end

  # Language- and ecosystem-level installers used by `tool-packages`.
  #
  # Kept separate from `PackageManager` because these install into the user's
  # home, need no sudo (except snap), and each has its own name grammar.
  enum ToolBackend
    CargoBinstall
    Cargo
    Snap
    Pipx
    UvTool
    NpmGlobal
    GoInstall

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "cargo-binstall" then CargoBinstall
      when "cargo"          then Cargo
      when "snap"           then Snap
      when "pipx"           then Pipx
      when "uv-tool"        then UvTool
      when "npm-global"     then NpmGlobal
      when "go-install"     then GoInstall
      end
    end

    def self.config_names : Array(String)
      values.map(&.config_name)
    end

    def config_name : String
      case self
      in .cargo_binstall? then "cargo-binstall"
      in .cargo?          then "cargo"
      in .snap?           then "snap"
      in .pipx?           then "pipx"
      in .uv_tool?        then "uv-tool"
      in .npm_global?     then "npm-global"
      in .go_install?     then "go-install"
      end
    end

    # The executable that must be on PATH. Note that `uv-tool` runs `uv` and
    # `npm-global` runs `npm` — the backend id names the install strategy, not
    # the binary.
    def command : String
      case self
      in .cargo_binstall? then "cargo-binstall"
      in .cargo?          then "cargo"
      in .snap?           then "snap"
      in .pipx?           then "pipx"
      in .uv_tool?        then "uv"
      in .npm_global?     then "npm"
      in .go_install?     then "go"
      end
    end

    def install_argv(package : ToolPackage) : Array(String)
      name = package.name
      version = package.version
      case self
      in .cargo_binstall?
        ["cargo-binstall", "--no-confirm", version ? "#{name}@#{version}" : name]
      in .cargo?
        version ? ["cargo", "install", "--locked", "--version", version, name] : ["cargo", "install", "--locked", name]
      in .snap?
        version ? ["sudo", "snap", "install", name, "--channel", version] : ["sudo", "snap", "install", name]
      in .pipx?
        ["pipx", "install", version ? "#{name}==#{version}" : name]
      in .uv_tool?
        ["uv", "tool", "install", version ? "#{name}==#{version}" : name]
      in .npm_global?
        ["npm", "install", "-g", version ? "#{name}@#{version}" : name]
      in .go_install?
        # Go has no unpinned install form, so an unpinned package becomes
        # `@latest` rather than an argument Go would reject.
        ["go", "install", "#{name}@#{version || "latest"}"]
      end
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # A `tool-packages` item: a registry identifier with an optional pin.
  struct ToolPackage
    getter name : String
    getter version : String?

    def initialize(@name : String, @version : String? = nil)
    end

    def to_s(io : IO) : Nil
      io << @name
      version = @version
      io << '@' << version if version
    end
  end
end
