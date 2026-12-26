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
      @lock_file.try do |lock|
        inputs << "lockFile=#{lock}"
        # With `locked`, the lock file decides which versions are installed,
        # so its bytes are input like the config's are. Only the path was
        # hashed: a lock moved to new versions left the step "installed" on
        # the old ones.
        inputs << "lockFileContent=#{File.file?(lock) ? File.read(lock) : MISSING_CONFIG}"
      end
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
  #
  # A named kind is what lets a profile say `kind: RUSTUP` and nothing else:
  # the interpreter the script needs, the flag that stops it asking questions,
  # the variables that fix where it installs, and the file whose presence
  # means it already ran are facts about the installer, not choices.
  # `GENERIC` knows none of them and takes them from the profile.
  enum ToolchainKind
    Rustup
    Juliaup
    Sdkman
    Nvm
    Generic

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "rustup"  then Rustup
      when "juliaup" then Juliaup
      when "sdkman"  then Sdkman
      when "nvm"     then Nvm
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
      in .nvm?     then "NVM"
      in .generic? then "GENERIC"
      end
    end

    # What runs the script when the profile does not say. SDKMAN's and nvm's
    # installers are bash scripts and say so in their shebang; handing them to
    # `sh` only worked where `sh` happens to be bash, which it is on Arch and
    # is not on Debian or Ubuntu.
    def interpreter : ShellKind
      case self
      in .sdkman?, .nvm?                then ShellKind::Bash
      in .rustup?, .juliaup?, .generic? then ShellKind::Sh
      end
    end

    # The flag that makes the installer take its defaults instead of asking.
    # Fluxion closes stdin, so without it rustup-init stops at its first
    # question and fails; there is no run in which the prompt could be
    # answered.
    def unattended_flag : String?
      case self
      in .rustup?                   then "-y"
      in .juliaup?                  then "--yes"
      in .sdkman?, .nvm?, .generic? then nil
      end
    end

    # Where each installer is told to install, relative to the home directory.
    # Stated rather than left to the installer's own guess so that the probe
    # and the installer cannot disagree about where to look.
    def install_environment(home : String) : Hash(String, String)
      case self
      in .rustup?
        {
          "RUSTUP_INIT_SKIP_PATH_CHECK" => "yes",
          "CARGO_HOME"                  => File.join(home, ".cargo"),
          "RUSTUP_HOME"                 => File.join(home, ".rustup"),
        }
      in .sdkman? then {"SDKMAN_DIR" => File.join(home, ".sdkman")}
      in .nvm?    then {"NVM_DIR" => File.join(home, ".nvm")}
      in .juliaup?, .generic?
        {} of String => String
      end
    end

    # The file that exists once the installer has run, or nil when only the
    # profile can know (`creates:`).
    def marker(home : String) : String?
      case self
      in .rustup?  then File.join(home, ".cargo", "bin", "rustup")
      in .juliaup? then File.join(home, ".juliaup", "bin", "juliaup")
      in .sdkman?  then File.join(home, ".sdkman", "bin", "sdkman-init.sh")
      in .nvm?     then File.join(home, ".nvm", "nvm.sh")
      in .generic? then nil
      end
    end

    # Files a shell sources to get the toolchain, for the installers whose
    # tool is a shell function rather than a binary in a bin directory.
    def environment_files(home : String) : Array(String)
      case self
      in .nvm?    then [File.join(home, ".nvm", "nvm.sh")]
      in .sdkman? then [File.join(home, ".sdkman", "bin", "sdkman-init.sh")]
      in .rustup?, .juliaup?, .generic?
        [] of String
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
  # of piping them to a shell because the URL is unchanged. `fluxion pin`
  # computes and refreshes the digest.
  class ToolchainStep < Step
    include ExportsEnvironment

    DEFAULT_TIMEOUT = 15.minutes

    getter toolchain : ToolchainKind
    getter install_script_url : String
    getter sha256 : Checksum
    getter install_args : Array(String)

    # The interpreter the profile asked for; nil means the kind's own.
    getter shell : ShellKind?

    # Variables for the installer itself, on top of the kind's.
    getter environment : Array(ShellEnvironmentVariable)

    # A path that exists once the installer has run: the profile's `creates`,
    # or the kind's own marker. Nil only for a `GENERIC` installer that
    # declared none, which is then never known to be installed.
    getter creates : String?

    getter exports : StepExports
    getter timeout : Time::Span

    def initialize(
      name : String,
      @toolchain : ToolchainKind,
      @install_script_url : String,
      @sha256 : Checksum,
      @install_args : Array(String) = [] of String,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
      @shell : ShellKind? = nil,
      @environment : Array(ShellEnvironmentVariable) = [] of ShellEnvironmentVariable,
      @creates : String? = nil,
      @exports : StepExports = StepExports.none,
      @timeout : Time::Span = DEFAULT_TIMEOUT,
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

    def interpreter : ShellKind
      @shell || @toolchain.interpreter
    end

    # The arguments the installer is run with: the profile's, plus the kind's
    # unattended flag when the profile left it out.
    def effective_args : Array(String)
      flag = @toolchain.unattended_flag
      return @install_args if flag.nil? || @install_args.includes?(flag)
      [flag] + @install_args
    end

    # A re-pinned installer is a different installer, and neither the URL nor
    # the digest is part of the item key.
    def content_digest : String?
      Step.digest_of(["url=#{@install_script_url}", "sha256=#{@sha256.value}"] +
                     @install_args.map { |argument| "arg=#{argument}" })
    end
  end

  # A plugin or theme cloned into Oh My Zsh's custom directory.
  #
  # Pinned to a commit like everything else Fluxion fetches and then runs —
  # a zsh plugin is code sourced into every shell the user opens.
  struct OhMyZshAddon
    enum Kind
      Plugin
      Theme

      # The directory under `custom/` this kind lives in.
      def directory : String
        plugin? ? "plugins" : "themes"
      end
    end

    NAME_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/

    getter kind : Kind
    getter name : String
    getter url : String
    getter ref : String

    def initialize(@kind : Kind, @name : String, @url : String, @ref : String)
    end

    def path(custom_dir : String) : String
      File.join(custom_dir, @kind.directory, @name)
    end
  end

  # `type: oh-my-zsh` — install Oh My Zsh at an exact commit, with the custom
  # plugins and themes the profile lists.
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
    getter addons : Array(OhMyZshAddon)

    # Whether an existing `~/.zshrc` is left alone. On by default: the file is
    # usually the user's own, often a symlink into their dotfiles, and the
    # installer's alternative is to move it aside and write a template.
    getter? keep_zshrc : Bool

    def initialize(
      name : String,
      @revision : String,
      @sha256 : Checksum,
      @install_dir : String = DEFAULT_INSTALL_DIR,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
      @addons : Array(OhMyZshAddon) = [] of OhMyZshAddon,
      @keep_zshrc : Bool = true,
      @custom_dir : String? = nil,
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

    # Where plugins and themes go: `$ZSH_CUSTOM`, which is `custom/` inside
    # the install unless the profile's zshrc moves it.
    def custom_dir : String
      @custom_dir || File.join(@install_dir, "custom")
    end

    # The install itself, then each addon under its own path, so one plugin
    # that fails to clone is one failed item and can be forgotten or retried
    # by name.
    def items : Array(ItemRef)
      [item(@install_dir, "oh-my-zsh", @name)] +
        @addons.map { |addon| item(addon.path(custom_dir), "oh-my-zsh-#{addon.kind.directory}", addon.name) }
    end

    def addon_at(path : String) : OhMyZshAddon?
      @addons.find { |addon| addon.path(custom_dir) == path }
    end

    # Pins live in no item key, so moving one would otherwise leave a
    # completed phase looking unchanged.
    def content_digest : String?
      Step.digest_of(["revision=#{@revision}", "sha256=#{@sha256.value}"] +
                     @addons.map { |addon| "#{addon.kind.directory}/#{addon.name}=#{addon.url}@#{addon.ref}" })
    end

    # The installer's pin for the install itself, an addon's own pin for the
    # addon: adding a plugin is no news about the ones already there.
    def item_digest(key : String) : String?
      if addon = addon_at(key)
        return Step.digest_of(["#{addon.kind.directory}/#{addon.name}=#{addon.url}@#{addon.ref}"])
      end
      Step.digest_of(["revision=#{@revision}", "sha256=#{@sha256.value}"])
    end

    def summary : String
      return "oh-my-zsh @ #{@revision[0, 7]}" if @addons.empty?
      "oh-my-zsh @ #{@revision[0, 7]} + #{Text.pluralize(@addons.size, "addon")}"
    end
  end
end
