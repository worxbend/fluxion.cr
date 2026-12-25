module Fluxion
  # Shared by the kinds that hand their work to another tool.
  #
  # Each carries a path to that tool's own config rather than a description of
  # the work, so the item key says nothing about what will actually happen.
  # This is what lets the fingerprint see through the path to the file — and to
  # the step's own knobs — without Fluxion learning a schema it does not own.
  module DelegatedConfig
    # Stands in for a config that is not on disk. Framed like any other value,
    # so it cannot be produced by a real file's contents of the same bytes.
    MISSING_CONFIG = "\0missing"

    def content_digest : String?
      digest = Digest::SHA256.new
      # A missing config digests as its absence rather than as "no digest".
      # Returning nil would make `Recorder#recorded` skip the comparison and
      # report the step still installed, which is the opposite of what a
      # vanished config means.
      #
      # Every config of the step, in order: a step that applies a list reads
      # them all, and reordering an overlay changes which link wins. One
      # config frames exactly as it did before lists existed, so state written
      # by an earlier release still matches.
      delegated_configs.each do |path|
        body = File.file?(path) ? File.read(path) : MISSING_CONFIG
        append(digest, "config", body)
      end
      # The knobs that change what the delegate is asked to do live on the step,
      # not in the item key (which is the config path) and not in the file. A
      # digest over the file alone left `only:`, `skip:`, `locked:` and
      # `lockFile:` invisible to the fingerprint, so narrowing a profile to two
      # tools left a completed phase looking unchanged.
      delegation_inputs.each { |value| append(digest, "input", value) }
      digest.hexfinal
    rescue File::Error
      nil
    end

    # Anything beyond the config path that changes the delegated invocation.
    # Empty for a kind whose only input is the path. Every entry has to carry
    # its own role (`only=docker`, not `docker`), because the digest sees a
    # flat list: without the role, `only: [docker]` and `skip: [docker]` — two
    # opposite profiles — hash identically.
    def delegation_inputs : Array(String)
      [] of String
    end

    # Length-prefixed framing, the same shape `Store` uses for phase
    # fingerprints. Joining with a plain separator lets a value that contains
    # the separator impersonate a boundary, so a config file ending in
    # "foo\0bar" and a config "foo" followed by the input "bar" collide.
    private def append(digest : Digest::SHA256, key : String, value : String) : Nil
      digest << key.bytesize.to_s << ":" << key << value.bytesize.to_s << ":" << value
    end

    def delegated_config : String?
      config
    end

    def delegated_configs : Array(String)
      [config]
    end
  end

  class BinstallerProfileStep < Step
    include DelegatedConfig
    DEFAULT_INSTALLER_VERSION = "v0.5.0"

    getter config : String
    getter only : Array(String)
    getter skip : Array(String)
    getter? locked : Bool
    getter lock_file : String?
    getter installer_version : String

    def initialize(
      name : String,
      @config : String,
      @only : Array(String) = [] of String,
      @skip : Array(String) = [] of String,
      @locked : Bool = false,
      @lock_file : String? = nil,
      @installer_version : String = DEFAULT_INSTALLER_VERSION,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def delegation_inputs : Array(String)
      inputs = [] of String
      @only.each { |tool| inputs << "only=#{tool}" }
      @skip.each { |tool| inputs << "skip=#{tool}" }
      inputs << "locked=#{@locked}"
      @lock_file.try { |lock| inputs << "lockFile=#{lock}" }
      inputs
    end

    def kind : String
      "binstaller-profile"
    end

    def item_type : ItemType
      ItemType::BinstallerProfile
    end

    def items : Array(ItemRef)
      [item(@config, "binstaller-profile", @name)]
    end

    def summary : String
      return "binstaller profile (#{@only.size} selected)" unless @only.empty?
      "binstaller profile #{File.basename(@config)}"
    end
  end

  # `type: nerd-fonts` — install Nerd Font families via `nerd-fonts-installer`.
  #
  # A path to an installer config, never an inline font list: that file is the
  # installer's schema and its trust boundary, not Fluxion's. Fluxion used to
  # accept the list and render it at run time, which made it the owner of a
  # schema it could neither validate nor keep in step with upstream.
  class NerdFontsStep < Step
    include DelegatedConfig

    DEFAULT_INSTALLER_VERSION = "v1.0.7"

    # Path to a nerd-fonts-installer config, in that tool's own format.
    getter config : String
    getter installer_version : String

    def initialize(
      name : String,
      @config : String,
      @installer_version : String = DEFAULT_INSTALLER_VERSION,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "nerd-fonts"
    end

    def item_type : ItemType
      ItemType::NerdFont
    end

    # One item, not one per family.
    #
    # Fluxion used to expand an inline font list into an item each, but the
    # executor ignores the item and runs the whole installer — so a profile
    # naming 42 families invoked the installer 42 times, each one doing all 42.
    # A config path is opaque by design, and this step either ran the installer
    # or it did not.
    def items : Array(ItemRef)
      [item(@config, "nerd-fonts", @name)]
    end

    def summary : String
      "nerd fonts from #{File.basename(@config)}"
    end
  end

  # `type: dotbot` — apply dotfiles with `dotbot-go`.
  #
  # One config, or a list applied in order. The list is how a dotfiles
  # repository is really laid out: a shared config at the root and overlays
  # beside it, each resolving its link sources from its own directory. Every
  # config is its own item — run, probed and reported separately — because
  # dotbot is invoked once per file, and "the overlay is missing two links" is
  # a different answer from "the dotfiles are not applied".
  class DotbotStep < Step
    include DelegatedConfig
    DEFAULT_INSTALLER_VERSION = "v0.4.2"

    getter configs : Array(String)
    getter installer_version : String

    def initialize(
      name : String,
      config : String | Array(String),
      @installer_version : String = DEFAULT_INSTALLER_VERSION,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      @configs = config.is_a?(String) ? [config] : config
      raise ArgumentError.new("a dotbot step needs at least one config") if @configs.empty?
      super(name, description, continue_on_error, probe_command)
    end

    # The first config: what a single-config step has always answered with.
    def config : String
      @configs.first
    end

    def delegated_configs : Array(String)
      @configs
    end

    def kind : String
      "dotbot"
    end

    def item_type : ItemType
      ItemType::Dotbot
    end

    # A lone config is shown under the step's name, as it always was. Several
    # are shown by path: three lines all reading "dotfiles" say nothing about
    # which of them is the one that drifted.
    def items : Array(ItemRef)
      return [item(config, "dotfiles", @name)] if @configs.size == 1
      @configs.map { |path| item(path, "dotfiles", path) }
    end

    def summary : String
      return "dotfiles from #{config}" if @configs.size == 1
      "dotfiles from #{@configs.size} configs, starting with #{config}"
    end
  end

  # Upstream toolchain installers that ship their own bootstrap script.
  enum ToolchainKind
    Rustup
    Juliaup
    Sdkman
    Generic

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "rustup"  then Rustup
      when "juliaup" then Juliaup
      when "sdkman"  then Sdkman
      when "generic" then Generic
      end
    end

    # The config spelling is uppercase for this kind, unlike every other enum,
    # matching `kind: RUSTUP` in the documented schema.
    def config_name : String
      case self
      in .rustup?  then "RUSTUP"
      in .juliaup? then "JULIAUP"
      in .sdkman?  then "SDKMAN"
      in .generic? then "GENERIC"
      end
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # `type: toolchain` — run an upstream toolchain installer script.
  #
  # `sha256` is mandatory and updates are fail-closed on purpose: when upstream
  # changes the script, the run stops so a human reviews the new bytes instead
  # of piping them to a shell because the URL is unchanged.
  class ToolchainStep < Step
    getter toolchain : ToolchainKind
    getter install_script_url : String
    getter sha256 : Checksum
    getter install_args : Array(String)

    # File to source after install so later steps in the same run can see the
    # new toolchain without a full shell reload.
    getter post_install_env_source : String?

    def initialize(
      name : String,
      @toolchain : ToolchainKind,
      @install_script_url : String,
      @sha256 : Checksum,
      @install_args : Array(String) = [] of String,
      @post_install_env_source : String? = nil,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "toolchain"
    end

    def item_type : ItemType
      ItemType::Toolchain
    end

    def items : Array(ItemRef)
      [item(@name, "toolchain", @toolchain.config_name)]
    end

    def summary : String
      "#{@toolchain} toolchain"
    end
  end

  # `type: oh-my-zsh` — install Oh My Zsh at an exact commit.
  #
  # `revision` must be a full 40-character commit: `master` and mutable tags
  # would make `sha256` meaningless, since the bytes it pins could change
  # under the same reference.
  class OhMyZshStep < Step
    DEFAULT_INSTALL_DIR = "~/.oh-my-zsh"
    COMMIT_PATTERN      = /\A[0-9a-f]{40}\z/

    getter install_dir : String
    getter revision : String
    getter sha256 : Checksum

    def initialize(
      name : String,
      @revision : String,
      @sha256 : Checksum,
      @install_dir : String = DEFAULT_INSTALL_DIR,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def self.commit?(revision : String) : Bool
      revision.matches?(COMMIT_PATTERN)
    end

    def kind : String
      "oh-my-zsh"
    end

    def item_type : ItemType
      ItemType::OhMyZsh
    end

    def items : Array(ItemRef)
      [item(@install_dir, "oh-my-zsh", @name)]
    end

    def summary : String
      "oh-my-zsh @ #{@revision[0, 7]}"
    end
  end
end
