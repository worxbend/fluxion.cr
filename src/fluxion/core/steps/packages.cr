module Fluxion
  # A pre-install action a package entry may run before its own packages, such
  # as refreshing metadata or upgrading the system. Kept as typed data rather
  # than a free-form command so `plan` can preview it and validation can reject
  # a verb the selected manager does not have.
  struct PackageAction
    getter action : String
    getter args : Array(String)

    def initialize(action : String, @args : Array(String) = [] of String)
      @action = action.strip.downcase
    end

    # Which verbs exist is the manager's own knowledge, alongside its install
    # and query argv — these two read as questions about an action, so they
    # stay here and forward.
    def self.supported?(manager : PackageManager, action : String) : Bool
      manager.supports_action?(action)
    end

    def self.supported_for(manager : PackageManager) : Array(String)
      manager.supported_actions
    end

    def to_s(io : IO) : Nil
      io << @action
      @args.each { |arg| io << ' ' << arg }
    end
  end

  # `type: packages` — install system packages with the host package manager.
  #
  # Each package is installed in its own process. That is the whole point of
  # the kind: if `git` works and `some-wrong-name` does not, the user gets git
  # and one clear error, not a transaction that rolled back everything.
  class PackagesStep < Step
    DEFAULT_TIMEOUT = 10.minutes

    # One pacman package can be several gigabytes (a TeX distribution, a CUDA
    # toolkit, a game), and ten minutes is not enough to download that on an
    # ordinary connection. Killing pacman in the middle of a transaction is
    # also the expensive kind of failure, so its allowance errs long.
    PACMAN_TIMEOUT = 2.hours

    getter package_manager : PackageManager
    getter packages : Array(String)
    getter actions : Array(PackageAction)

    # How long one install command may run, when the profile says
    # (`spec.timeout`). Nil leaves it to `#install_timeout`'s default for the
    # manager.
    getter timeout : Time::Span?

    # A repository package is a download and an unpack. An AUR package is a
    # build: a Rust or C++ program from source, or a `-git` package that
    # clones first, routinely takes longer than ten minutes, and the item
    # was then killed and reported failed with most of the work done.
    AUR_TIMEOUT = 2.hours

    def initialize(
      name : String,
      @package_manager : PackageManager,
      @packages : Array(String),
      @actions : Array(PackageAction) = [] of PackageAction,
      description : String? = nil,
      continue_on_error : Bool = true,
      probe_command : String? = nil,
      @timeout : Time::Span? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "packages"
    end

    # How long a command that installs one package may run.
    def install_timeout : Time::Span
      @timeout || default_install_timeout
    end

    private def default_install_timeout : Time::Span
      return AUR_TIMEOUT if @package_manager.aur?
      @package_manager.pacman? ? PACMAN_TIMEOUT : DEFAULT_TIMEOUT
    end

    # How long a command that installs `count` packages together may run.
    #
    # An AUR helper builds its packages one after another, so the batch gets
    # one package's time per member, declared or not.
    #
    # For a repository manager the batch is one transaction. Without a
    # declared timeout it gets the per-package allowances added up — but
    # never less than a single package would have had. A declared timeout is
    # the profile's word on how long a transaction may take, and is used as is.
    def batch_timeout(count : Int32) : Time::Span
      return install_timeout * count if @package_manager.aur?
      @timeout || {install_timeout, DEFAULT_TIMEOUT * count}.max
    end

    # How long a pre-install action may run. The pacman actions are all a
    # full system upgrade, which gets what `system-update` gets.
    def action_timeout : Time::Span
      @timeout || (@package_manager.pacman? || @package_manager.aur? ? SystemUpdateStep::DEFAULT_TIMEOUT : DEFAULT_TIMEOUT)
    end

    def item_type : ItemType
      ItemType::Package
    end

    def required_commands : Array(String)
      [@package_manager.command]
    end

    def item_package_manager : PackageManager?
      @package_manager
    end

    # A guess, and a good one for the commands other kinds ask for: the
    # `flatpak`, `paru` and `git` packages install the commands of those names.
    def provided_commands : Array(String)
      @packages
    end

    def items : Array(ItemRef)
      @packages.map { |package| item(package, "package") }
    end

    # Pre-install actions decide part of what this step does, and nothing else
    # the phase fingerprint reads can see them: they are not packages, so they
    # are in no item key, and the step has no other hashed input. Without this,
    # changing `actions: [update]` to `actions: [upgrade]` left a completed
    # phase's fingerprint identical, the orchestrator skipped the phase, and
    # the new action never ran.
    #
    # nil when there are no actions, so the ordinary packages step — which is
    # nearly all of them — fingerprints exactly as it did before.
    def content_digest : String?
      return if @actions.empty?
      Digest::SHA256.hexdigest(@actions.map(&.to_s).join('\0'))
    end

    # Nothing: a package is its name, and whether it is installed is the
    # probe's whole answer. The step's actions say nothing about any one
    # package — they run exactly when one is going to be installed — so
    # recording them beside each package called every package Fluxion had
    # installed outdated the day an action was added, and sent all of them
    # back through the package manager with a full upgrade in front.
    def item_digest(key : String) : String?
      nil
    end

    def summary : String
      "#{@packages.size} #{@package_manager} #{Text.singular_or_plural(@packages.size, "package")}"
    end
  end

  # Which Flatpak installation a remote or an application belongs to.
  #
  # Flatpak keeps two, with separate remotes and separate applications: the
  # system-wide one under /var/lib/flatpak and one per user under
  # ~/.local/share/flatpak. Left to itself the CLI picks the system one, asks
  # which is meant when a remote of the same name exists in both, and changes
  # the system one through a polkit prompt — none of which an unattended run
  # can rely on. So every flatpak command Fluxion builds names its scope, and
  # a system-scope change runs through sudo like any other privileged command.
  enum FlatpakScope
    System
    User

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "system" then System
      when "user"   then User
      end
    end

    def config_name : String
      to_s.downcase
    end

    # The option that selects this installation: `--system` or `--user`.
    def flag : String
      "--#{config_name}"
    end

    # Argv for a flatpak subcommand that changes this installation. The leading
    # "sudo" is the usual marker the shell runner rewrites.
    def mutating_argv(arguments : Array(String)) : Array(String)
      prefix = system? ? ["sudo", "flatpak"] : ["flatpak"]
      prefix + arguments
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # One ref a `flatpak-packages` step installs, as the profile wrote it.
  #
  # Usually a bare id (`org.mozilla.firefox`). Flatpak also accepts a branch
  # (`org.freedesktop.Platform//24.08`), an architecture, and a leading `app/`
  # or `runtime/`; those are needed to pick one of several branches of a
  # runtime. Install is handed the reference untouched, but the installed list
  # prints the id and the branch in separate columns, so asking it for the
  # whole string never matched and such an item read as missing for ever.
  struct FlatpakRef
    getter id : String
    getter arch : String?
    getter branch : String?

    def initialize(@id : String, @arch : String? = nil, @branch : String? = nil)
    end

    def self.parse(reference : String) : self
      parts = reference.split('/')
      parts.shift if parts.size > 1 && parts.first.in?("app", "runtime")
      new(parts[0], parts[1]?.presence, parts[2]?.presence)
    end

    # Whether an installed ref with this id, architecture and branch is the
    # one the profile asked for. A part the profile left out matches any.
    def matches?(id : String, arch : String?, branch : String?) : Bool
      return false unless id == @id
      return false if @arch && arch != @arch
      return false if @branch && branch != @branch
      true
    end
  end

  # `type: flatpak` — install Flatpak applications from a remote.
  class FlatpakStep < Step
    DEFAULT_REMOTE = "flathub"

    # Per application. The first one of a run usually brings its runtime
    # along — the GNOME or KDE platform plus GL drivers, well over a gigabyte —
    # which a slow link does not finish in the fifteen minutes this used to be.
    DEFAULT_TIMEOUT = 1.hour

    getter remote : String
    getter app_ids : Array(String)
    getter scope : FlatpakScope
    getter timeout : Time::Span

    def initialize(
      name : String,
      @app_ids : Array(String),
      @remote : String = DEFAULT_REMOTE,
      description : String? = nil,
      continue_on_error : Bool = true,
      probe_command : String? = nil,
      @scope : FlatpakScope = FlatpakScope::System,
      @timeout : Time::Span = DEFAULT_TIMEOUT,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "flatpak"
    end

    def item_type : ItemType
      ItemType::Flatpak
    end

    def required_commands : Array(String)
      ["flatpak"]
    end

    def item_package_manager : PackageManager?
      PackageManager::Flatpak
    end

    # The scope is part of the tag so that moving a step from one installation
    # to the other changes the phase fingerprint and the phase runs again. The
    # system tag stays the bare word it was before scopes existed, so a profile
    # that never mentions one fingerprints as it always did.
    def items : Array(ItemRef)
      tag = @scope.system? ? "flatpak" : "flatpak-#{@scope}"
      @app_ids.map { |app_id| item(app_id, tag) }
    end

    def summary : String
      "#{Text.pluralize(@app_ids.size, "flatpak app")} from #{@remote} (#{@scope})"
    end
  end

  # `type: tool-packages` — install from a language or ecosystem registry.
  #
  # Separate from `packages` because these backends install into the user's
  # home, need no sudo, and have their own name grammars — but they share the
  # one-process-per-package isolation, so a yanked crate does not block the
  # other nineteen.
  class ToolPackagesStep < Step
    getter backend : ToolBackend
    getter packages : Array(ToolPackage)

    def initialize(
      name : String,
      @backend : ToolBackend,
      @packages : Array(ToolPackage),
      description : String? = nil,
      continue_on_error : Bool = true,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "tool-packages"
    end

    def item_type : ItemType
      ItemType::ToolPackage
    end

    def required_commands : Array(String)
      [@backend.command]
    end

    def items : Array(ItemRef)
      @packages.map { |package| item(package.name, @backend.config_name, package.to_s) }
    end

    # A version pin is in the item's label and in no key. Most backends have
    # no probe, so a package is skipped on the record of having installed it —
    # and with the pin in nothing that is compared, moving it from 5.0 to 6.0
    # was reported unchanged while 5.0 stayed installed.
    def content_digest : String?
      Step.digest_of(@packages.select(&.version).map(&.to_s))
    end

    def item_digest(key : String) : String?
      version = @packages.find { |package| package.name == key }.try(&.version)
      version.try { |pin| Step.digest_of(["version=#{pin}"]) }
    end

    def summary : String
      "#{@packages.size} #{@backend} #{Text.singular_or_plural(@packages.size, "package")}"
    end
  end

  # A SDKMAN candidate, optionally pinned. SDKMAN has no argv interface — it is
  # a set of shell functions — so this kind is driven through a sourced shell
  # command rather than a direct process.
  struct SdkmanCandidate
    getter candidate : String
    getter version : String?

    def initialize(@candidate : String, @version : String? = nil)
    end

    def to_s(io : IO) : Nil
      io << @candidate
      version = @version
      io << ' ' << version if version
    end
  end

  # `kind: sdkman-packages` — install SDKMAN candidates.
  class SdkmanPackagesStep < Step
    getter candidates : Array(SdkmanCandidate)

    def initialize(
      name : String,
      @candidates : Array(SdkmanCandidate),
      description : String? = nil,
      continue_on_error : Bool = true,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "sdkman-packages"
    end

    def item_type : ItemType
      ItemType::SdkmanPackage
    end

    def items : Array(ItemRef)
      @candidates.map { |candidate| item(key_of(candidate), "sdkman", candidate.to_s) }
    end

    # The candidate's name, and what state has always recorded — unless the
    # step lists several versions of it, which then need a key each.
    #
    # Keyed by the name alone, `java 17` and `java 21` in one step were one
    # item twice: both looked up the first entry, 17 was installed twice over
    # and 21 never. `@` cannot be part of a candidate or a version.
    def key_of(candidate : SdkmanCandidate) : String
      version = candidate.version
      return candidate.candidate unless version && @candidates.count { |other| other.candidate == candidate.candidate } > 1

      "#{candidate.candidate}@#{version}"
    end

    def candidate_for(key : String) : SdkmanCandidate?
      @candidates.find { |candidate| key_of(candidate) == key }
    end

    def summary : String
      Text.pluralize(@candidates.size, "SDKMAN candidate")
    end
  end

  # `type: system-update` — refresh metadata and upgrade the whole system.
  class SystemUpdateStep < Step
    DEFAULT_TIMEOUT = 2.hours

    getter package_manager : PackageManager

    # `zypper dup` / `apt full-upgrade`. Required on rolling releases such as
    # Tumbleweed, where a plain `update` is the wrong verb.
    getter? dist_upgrade : Bool

    # Refresh metadata and stop. Mutually exclusive with `dist_upgrade`: one
    # asks for the largest possible upgrade and the other for none at all.
    getter? refresh_only : Bool

    getter timeout : Time::Span

    def initialize(
      name : String,
      @package_manager : PackageManager,
      @dist_upgrade : Bool = false,
      @refresh_only : Bool = false,
      @timeout : Time::Span = DEFAULT_TIMEOUT,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "system-update"
    end

    def item_type : ItemType
      ItemType::SystemUpdate
    end

    def required_commands : Array(String)
      [@package_manager.command]
    end

    def item_package_manager : PackageManager?
      @package_manager
    end

    def items : Array(ItemRef)
      [item(@package_manager.config_name, "system-update")]
    end

    # Unless the profile says how to tell that the system is current: a
    # `probeCommand` (no pending updates, say) is then asked like any other.
    def repeats_every_apply? : Bool
      @probe_command.nil?
    end

    def summary : String
      return "refresh #{@package_manager} metadata" if @refresh_only
      return "#{@package_manager} distribution upgrade" if @dist_upgrade
      "#{@package_manager} system update"
    end
  end
end
