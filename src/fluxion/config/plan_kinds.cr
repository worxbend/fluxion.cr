module Fluxion::Config
  # The kinds a phase step may declare.
  #
  # One table, read by the manifest mapper, by `validate`, and by
  # `fluxion kinds`. Keeping it single-sourced is what stops the documented
  # list, the accepted list, and the executable list from drifting apart.
  module PlanKinds
    extend self

    enum Category
      Packages
      Apps
      Sdkman
      Installer
      Control

      def config_name : String
        to_s.downcase
      end
    end

    struct Kind
      getter id : String
      getter summary : String
      getter category : Category

      # The package manager a package kind installs with. Nil for kinds where
      # the manifest picks one, or where the concept does not apply.
      getter package_manager : PackageManager?

      def initialize(@id : String, @summary : String, @category : Category,
                     @package_manager : PackageManager? = nil)
      end

      # Pre-install actions this kind's `spec.actions` accepts.
      #
      # Asked of the manager rather than written out here. It used to be a
      # literal per kind, and those literals were verbatim copies of the
      # action table in core — the parser validated against the
      # core copy while `fluxion kinds` printed this one, with nothing
      # comparing them. A new action added to one was either silently rejected
      # or silently undocumented, which is exactly the drift this table's own
      # header comment claims it prevents.
      #
      # Empty for a kind with no manager of its own, which is what
      # `aur-packages` needs: its helper is chosen from `spec.packageManager`
      # at parse time, so the kind names none and documents none.
      def package_actions : Array(String)
        @package_manager.try { |manager| PackageAction.supported_for(manager) } || [] of String
      end
    end

    # Declaration order is also the order `fluxion kinds` prints and the
    # tie-break order for did-you-mean suggestions.
    ALL = [
      Kind.new("apt-packages", "Install packages with apt.", Category::Packages, PackageManager::Apt),
      Kind.new("aur-packages", "Install AUR packages with paru or yay.", Category::Packages),
      Kind.new("aur-helper", "Make sure an AUR helper (paru or yay) is installed.", Category::Installer),
      Kind.new("cargo-packages", "Install crates with cargo.", Category::Packages, package_manager: PackageManager::Cargo),
      Kind.new("dnf-packages", "Install packages with dnf.", Category::Packages, PackageManager::Dnf),
      Kind.new("pacman-packages", "Install packages with pacman.", Category::Packages, PackageManager::Pacman),
      Kind.new("zypper-packages", "Install packages with zypper.", Category::Packages, PackageManager::Zypper),
      Kind.new("sdkman-packages", "Install SDKMAN candidates such as java or maven.", Category::Sdkman),
      Kind.new("flatpak-packages", "Install Flatpak applications.", Category::Apps),
      Kind.new("shell-scripts", "Run local or HTTPS-fetched shell scripts.", Category::Installer),
      Kind.new("commands", "Run shell or direct argv commands.", Category::Installer),
      Kind.new("file-writes", "Write files from inline content or a source path.", Category::Installer),
      Kind.new("nerd-fonts", "Install Nerd Font families via nerd-fonts-installer.", Category::Installer),
      Kind.new("dotfiles-apply", "Apply a Dotbot configuration via dotbot.", Category::Installer),
      Kind.new("binstaller-profile", "Install binaries from a binstaller BinaryDistributionProfile.", Category::Installer),
      Kind.new("user-groups", "Add the user to groups. Append-only; never removes membership.", Category::Installer),
      Kind.new("git-config", "Set git config entries at global, system or local scope.", Category::Installer),
      Kind.new("git-repo", "Clone git repositories at an exact commit.", Category::Installer),
      Kind.new("systemd-unit", "Enable, mask, start or stop systemd units.", Category::Installer),
      Kind.new("system-setting", "Set timezone, hostname, locale, NTP and the RTC mode.", Category::Installer),
      Kind.new("system-update", "Refresh package metadata or upgrade every installed package.", Category::Installer),
      Kind.new("gpg-key", "Import repository signing keys into a keyring.", Category::Installer),
      Kind.new("tool-packages", "Install via a language tool: cargo-binstall, pipx, snap, uv, npm, go.", Category::Installer),
      Kind.new("toolchain", "Install a language toolchain from its official installer script.", Category::Installer),
      Kind.new("oh-my-zsh", "Install Oh My Zsh at a pinned commit.", Category::Installer),
      Kind.new("default-shell", "Change the user's login shell.", Category::Installer),
      # The repository kinds are also reachable through `spec.sources`, which
      # sets each up before the first step that uses its manager. Having them
      # as step kinds too lets a profile place a repository at one exact point
      # of the run.
      Kind.new("apt-repository", "Add an apt repository, with its signing key.", Category::Installer),
      Kind.new("rpm-repository", "Add a dnf/yum repository, with its signing key.", Category::Installer),
      Kind.new("zypper-repository", "Add an openSUSE repository, with its signing key.", Category::Installer),
      Kind.new("pacman-repository", "Add a pacman repository to pacman.conf.", Category::Installer),
      Kind.new("flatpak-remote", "Add a Flatpak remote from a verified descriptor.", Category::Installer),
      Kind.new("interrupt", "Write a resumable checkpoint and stop cleanly.", Category::Control),
      Kind.new("shell-reload", "Re-exec the shell so earlier environment changes take effect.", Category::Control),
      Kind.new("assert", "Fail the run unless a command succeeds.", Category::Control),
      Kind.new("manual", "Describe a step the user has to carry out by hand.", Category::Control),
    ]

    def ids : Array(String)
      ALL.map(&.id)
    end

    # Lookup is on the already-normalized id, so `find("APT-PACKAGES")` misses
    # and the caller reports it with a suggestion rather than silently
    # accepting a spelling the docs do not describe.
    def find(id : String) : Kind?
      ALL.find { |kind| kind.id == id }
    end

    # Kinds that existed and no longer do.
    #
    # A retired kind is not a typo, so `suggestion_for` cannot help: the edit
    # distance from "binary-downloads" to every surviving kind is far outside
    # its budget, and the user would get a bare "unsupported step kind" with no
    # hint at all. Each entry says what took the job over.
    RETIRED = {
      "binary-downloads" => "binstaller now owns download, verification and install: " \
                            "move these entries into a BinaryDistributionProfile and point at it " \
                            "with kind: binstaller-profile",
    }

    def retired?(id : String) : String?
      RETIRED[id]?
    end

    def suggestion_for(id : String) : String?
      return if id.empty?
      budget = Math.max(2, id.size // 3)
      best : String? = nil
      best_distance = Int32::MAX

      ALL.each do |kind|
        distance = levenshtein(id, kind.id)
        next if distance > budget || distance >= best_distance
        best = kind.id
        best_distance = distance
      end

      best.try { |match| "Did you mean '#{match}'?" }
    end

    # Edit distance between two kind ids, used only to rank the suggestion
    # above. It lived on `StepParser` until nothing there wanted it: a module
    # that turns a `spec:` payload into a `Step` has no business exporting a
    # general string algorithm, and the one caller was always here.
    private def levenshtein(a : String, b : String) : Int32
      previous = (0..b.size).to_a
      current = Array.new(b.size + 1, 0)

      a.each_char_with_index do |a_char, i|
        current[0] = i + 1
        b.each_char_with_index do |b_char, j|
          cost = a_char == b_char ? 0 : 1
          current[j + 1] = Math.min(Math.min(current[j] + 1, previous[j + 1] + 1), previous[j] + cost)
        end
        previous = current.dup
      end

      previous[b.size]
    end

    # The internal step type each kind maps onto. Only the kinds whose spec
    # shape differs from their builder's — the package family, `file-writes`,
    # and `interrupt` — are absent, because the mapper handles those directly.
    STEP_TYPES = {
      "shell-scripts"      => "shell-script",
      "commands"           => "shell-command",
      "nerd-fonts"         => "nerd-fonts",
      "dotfiles-apply"     => "dotbot",
      "binstaller-profile" => "binstaller-profile",
      "user-groups"        => "user-groups",
      "git-config"         => "git-config",
      "git-repo"           => "git-repo",
      "systemd-unit"       => "systemd-unit",
      "system-setting"     => "system-setting",
      "system-update"      => "system-update",
      "gpg-key"            => "gpg-key",
      "tool-packages"      => "tool-packages",
      "toolchain"          => "toolchain",
      "oh-my-zsh"          => "oh-my-zsh",
      "default-shell"      => "default-shell",
      "apt-repository"     => "apt-repository",
      "rpm-repository"     => "rpm-repository",
      "zypper-repository"  => "zypper-repository",
      "pacman-repository"  => "pacman-repository",
      "flatpak-remote"     => "flatpak-remote",
      "aur-helper"         => "aur-helper",
      "shell-reload"       => "shell-reload",
      "assert"             => "assert",
      "manual"             => "manual",
    }
  end
end
