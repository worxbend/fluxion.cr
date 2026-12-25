module Fluxion
  # Distributions Fluxion knows how to bootstrap, declared as
  # `spec.target.os.distribution`.
  enum Distribution
    Fedora
    Arch
    OpenSuse
    Debian
    Ubuntu

    # Parses a config or `/etc/os-release` value. Returns nil rather than
    # raising so callers can attach the offending config path to the error.
    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "fedora"                          then Fedora
      when "arch", "archlinux", "arch-linux" then Arch
      when "endeavouros", "manjaro", "cachyos", "garuda"
        # Arch derivatives share pacman and the Arch package namespace, so
        # treating them as Arch is right for every decision Fluxion makes.
        Arch
      when "opensuse", "opensuse-tumbleweed", "opensuse-leap", "suse", "sles"
        OpenSuse
      when "debian"                     then Debian
      when "ubuntu", "pop", "linuxmint" then Ubuntu
      end
    end

    # The config spelling, which is also what error messages and JSON output
    # print. `OpenSuse` is `opensuse`, not `open_suse`.
    def config_name : String
      case self
      in .fedora?    then "fedora"
      in .arch?      then "arch"
      in .open_suse? then "opensuse"
      in .debian?    then "debian"
      in .ubuntu?    then "ubuntu"
      end
    end

    def family : OsFamily
      case self
      in .fedora?           then OsFamily::Fedora
      in .arch?             then OsFamily::Arch
      in .open_suse?        then OsFamily::Suse
      in .debian?, .ubuntu? then OsFamily::Debian
      end
    end

    # The package manager a profile is expected to use on this distribution.
    # `validate` reports a mismatch, because installing with the wrong manager
    # fails late and confusingly rather than at parse time.
    def package_managers : Array(PackageManager)
      case self
      in .fedora?           then [PackageManager::Dnf]
      in .arch?             then [PackageManager::Pacman, PackageManager::Paru, PackageManager::Yay]
      in .open_suse?        then [PackageManager::Zypper]
      in .debian?, .ubuntu? then [PackageManager::Apt]
      end
    end

    # The command that lists installed package names on this distribution.
    def installed_query_argv(explicit_only : Bool = false) : Array(String)
      case self
      in .fedora?, .open_suse? then ["rpm", "-qa", "--qf", "%{NAME}\\n"]
      in .arch?                then explicit_only ? ["pacman", "-Qqe"] : ["pacman", "-Qq"]
      in .debian?, .ubuntu?    then ["dpkg-query", "-W", "-f=${Package}\\n"]
      end
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # Coarser grouping used by manifest `when.osFamily` rules, where "any Debian
  # derivative" is the useful predicate rather than a specific distribution.
  enum OsFamily
    Debian
    Fedora
    Arch
    Suse

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "debian"                   then Debian
      when "fedora", "rhel", "redhat" then Fedora
      when "arch"                     then Arch
      when "suse", "opensuse"         then Suse
      end
    end

    # The canonical spelling of `value`, or `value` unchanged when it names no
    # member. For the places that compare written configuration against a host
    # fact and must accept every alias `from_config?` does, without turning an
    # unknown word into a failure.
    def self.canonicalise(value : String) : String
      from_config?(value).try(&.config_name) || value
    end

    def config_name : String
      to_s.downcase
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # CPU architectures Fluxion can select release assets for.
  enum Architecture
    Amd64
    Arm64

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "amd64", "x86_64", "x64" then Amd64
      when "arm64", "aarch64"       then Arm64
      end
    end

    # The canonical spelling of `value`, or `value` unchanged when it names no
    # member. For the places that compare written configuration against a host
    # fact and must accept every alias `from_config?` does, without turning an
    # unknown word into a failure.
    def self.canonicalise(value : String) : String
      from_config?(value).try(&.config_name) || value
    end

    def config_name : String
      case self
      in .amd64? then "amd64"
      in .arm64? then "arm64"
      end
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # The OS a profile declares it targets, as `spec.target.os`.
  #
  # It does not decide what runs — host facts and per-step `when` rules do. Its
  # one active role is catching a package manager the target could never have,
  # and even that yields to a `when` rule that narrows the distribution, since
  # such a step is meant for a different machine by construction.
  struct TargetOs
    getter distribution : Distribution
    getter release : String?

    def initialize(@distribution : Distribution, @release : String? = nil)
    end

    # True when the host is known to be a different distribution from the one
    # the profile declares. An unidentified host is not a mismatch: there is
    # nothing to compare, and refusing would lock out every unmapped distro.
    def differs_from?(host : HostFacts) : Bool
      actual = host.distribution
      !actual.nil? && actual != @distribution
    end

    def to_s(io : IO) : Nil
      io << @distribution
      release = @release
      io << ' ' << release if release
    end
  end

  # What Fluxion detected about the machine it is running on. Manifest `when`
  # rules match against this, never against the declared target.
  #
  # A plain value with every field optional: `Host.facts` fills it in from the
  # real machine, and a spec describes whatever host it wants to reason about.
  # A fact that could not be detected is nil (or empty) and matches nothing,
  # so a guard on it skips the step rather than guessing.
  struct HostFacts
    # The base distribution Fluxion maps the host onto: `arch` on CachyOS,
    # `ubuntu` on Pop!_OS. It decides the package manager.
    getter distribution : Distribution?
    getter family : OsFamily?

    # Raw `ID` from /etc/os-release — `cachyos` on CachyOS. Kept even when it
    # maps to no known `Distribution`, so error messages can name what was
    # actually found and `when: {distribution: cachyos}` can match it.
    getter distribution_id : String?
    getter version : String?
    getter codename : String?
    getter architecture : Architecture?
    getter pretty_name : String?
    getter hostname : String?

    # Vendors of the display adapters present: `amd`, `intel`, `nvidia`,
    # `other`. Nil when the PCI bus could not be read at all, which is
    # different from a machine that has no display adapter.
    getter gpus : Array(String)?

    # `laptop`, `desktop`, `server` or `other`.
    getter chassis : String?

    # `none` on bare metal, `vm` or `container`.
    getter virtualization : String?

    # The environment `when.env` is judged against. Part of the facts rather
    # than read from `ENV` during evaluation so a condition stays a pure
    # function of them.
    getter environment : Hash(String, String)

    def initialize(
      @distribution : Distribution? = nil,
      @family : OsFamily? = nil,
      @distribution_id : String? = nil,
      @version : String? = nil,
      @codename : String? = nil,
      @architecture : Architecture? = nil,
      @pretty_name : String? = nil,
      @hostname : String? = nil,
      @gpus : Array(String)? = nil,
      @chassis : String? = nil,
      @virtualization : String? = nil,
      @environment : Hash(String, String) = {} of String => String,
    )
    end

    # Every name `when.distribution` matches on this host: its own os-release
    # ID and the base distribution it maps to. So `cachyos` selects CachyOS
    # only, while `arch` selects Arch and every derivative of it.
    def distribution_names : Array(String)
      [@distribution_id, @distribution.try(&.config_name)].compact.uniq!
    end

    def to_s(io : IO) : Nil
      io << (@pretty_name || @distribution_id || "unknown host")
      architecture = @architecture
      io << " (" << architecture << ')' if architecture
    end
  end
end
