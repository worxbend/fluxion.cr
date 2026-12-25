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

    def initialize(
      name : String,
      @package_manager : PackageManager,
      @packages : Array(String),
      description : String? = nil,
      continue_on_error : Bool = true,
      probe_command : String? = nil,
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
    def items : Array(ItemRef)
      @packages.map { |package| item(package, "absent", "remove #{package}") }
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
    def removal_argv(package : String) : Array(String)
      return ["flatpak", "uninstall", "-y", "--noninteractive", package] if @package_manager.flatpak?
      ["sudo", "pacman", "-Rns", "--noconfirm", package]
    end
  end
end
