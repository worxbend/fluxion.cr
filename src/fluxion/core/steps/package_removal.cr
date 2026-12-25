module Fluxion
  # `state: absent` on a package kind — packages that must not be installed.
  #
  # Declared removal, and the only removal Fluxion does. Nothing is ever
  # removed because it disappeared from a profile: a package is removed when a
  # step names it and says `state: absent`, and stays named there so the next
  # machine the profile is applied to loses it as well.
  #
  # A step type of its own rather than a flag on `PackagesStep`, so that every
  # consumer that asks "what does this step install" — batching, the
  # fingerprint, the installed-probe — cannot mistake a removal for one.
  class PackageRemovalStep < Step
    getter package_manager : PackageManager
    getter packages : Array(String)

    # Which Flatpak installation the applications are removed from. Read for
    # `flatpak` only; a pacman package has one place to be.
    getter scope : FlatpakScope

    def initialize(
      name : String,
      @package_manager : PackageManager,
      @packages : Array(String),
      description : String? = nil,
      continue_on_error : Bool = true,
      probe_command : String? = nil,
      @scope : FlatpakScope = FlatpakScope::System,
    )
      super(name, description, continue_on_error, probe_command)
    end

    # The managers a removal can be declared for: the ones whose "is it
    # installed" answer is exact, so "already absent" can be told from
    # "remove it" without running anything that changes the host.
    def self.supports?(manager : PackageManager) : Bool
      manager.pacman? || manager.aur? || manager.flatpak?
    end

    def kind : String
      "package-removal"
    end

    def item_type : ItemType
      ItemType::PackageRemoval
    end

    def required_commands : Array(String)
      [@package_manager.flatpak? ? "flatpak" : "pacman"]
    end

    def item_package_manager : PackageManager?
      @package_manager
    end

    # The label says what will happen, because `plan` and the run log print
    # it next to "would run" and "ok", where a bare package name reads as an
    # installation.
    #
    # The user installation gets a tag of its own, as it does on the kind
    # that installs, so that moving a removal from one installation to the
    # other changes the phase fingerprint.
    def items : Array(ItemRef)
      tag = @package_manager.flatpak? && @scope.user? ? "absent-user" : "absent"
      @packages.map { |package| item(package, tag, "remove #{package}") }
    end

    def summary : String
      "remove #{@packages.size} #{@package_manager} #{Text.singular_or_plural(@packages.size, "package")}"
    end

    # Argv that removes one package. A leading "sudo" is the same marker it
    # is in `PackageManager#install_argv`.
    #
    # An AUR package is an ordinary pacman package once it is built, so the
    # helper is not involved: it would only prompt for a password on its own.
    # `-Rns` also drops the dependencies nothing else needs and the package's
    # config backups, which is what "this should not be here" means; pacman
    # still refuses, and the item fails, when another package depends on it.
    #
    # A Flatpak application is removed from the installation the step names,
    # and from the system one through sudo, exactly as it is installed there:
    # left to choose, `flatpak uninstall` asks polkit — which nobody answers
    # over ssh or on a console — and cannot decide at all when the application
    # is in both installations.
    def removal_argv(package : String) : Array(String)
      if @package_manager.flatpak?
        return @scope.mutating_argv(["uninstall", @scope.flag, "--noninteractive", "-y", package])
      end
      ["sudo", "pacman", "-Rns", "--noconfirm", PackageManager.pacman_local_name(package)]
    end
  end
end
