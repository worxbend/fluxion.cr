module Fluxion
  # `kind: aur-helper` — make sure an AUR helper is installed.
  #
  # `aur-packages` needs paru or yay, and neither is part of Arch: a fresh
  # install has to build one from the AUR with makepkg before the first AUR
  # package can be installed. Distributions built on Arch often package them
  # (CachyOS ships both), and there a repository install is all it takes. This
  # kind says "this machine has the helper" and leaves the how to the executor,
  # so one profile bootstraps either kind of machine.
  class AurHelperStep < Step
    AUR_BASE_URL = "https://aur.archlinux.org"

    # Building a `-bin` package is a download and a repack; a source build of
    # paru compiles Rust.
    DEFAULT_TIMEOUT = 30.minutes

    # `PackageManager::Paru` or `PackageManager::Yay`.
    getter helper : PackageManager

    # The AUR package built when no repository carries the helper.
    getter package : String

    # The commit of the AUR package's git repository to build. Nil builds
    # whatever is current, which is what a helper itself does for every
    # package after this one.
    getter commit : String?

    getter timeout : Time::Span

    def initialize(
      name : String,
      @helper : PackageManager,
      package : String? = nil,
      @commit : String? = nil,
      @timeout : Time::Span = DEFAULT_TIMEOUT,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      @package = package || AurHelperStep.default_package(@helper)
      super(name, description, continue_on_error, probe_command)
    end

    # The prebuilt variant: it needs no compiler, so the bootstrap takes
    # seconds and pulls in no toolchain the user did not ask for.
    def self.default_package(helper : PackageManager) : String
      "#{helper.command}-bin"
    end

    def kind : String
      "aur-helper"
    end

    def item_type : ItemType
      ItemType::AurHelper
    end

    def required_commands : Array(String)
      ["pacman"]
    end

    def command : String
      @helper.command
    end

    def provided_commands : Array(String)
      [command]
    end

    def clone_url : String
      "#{AUR_BASE_URL}/#{@package}.git"
    end

    def items : Array(ItemRef)
      [item(command, "aur-helper")]
    end

    # What is built decides part of what this step does, and the item key is
    # only the helper's name.
    def content_digest : String?
      Digest::SHA256.hexdigest("#{@package}\0#{@commit}")
    end

    def summary : String
      "AUR helper #{command}"
    end
  end
end
