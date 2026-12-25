require "system/user"
require "./host/hardware"

module Fluxion
  # Crystal exposes no effective-UID accessor, and the distinction matters:
  # under `sudo` the real UID is still the user's while the effective one is
  # root, and it is the effective one that decides what a step can do.
  lib LibCredentials
    fun geteuid : UInt32
  end

  # Detects what machine Fluxion is running on.
  #
  # Manifest `when` rules match against this, never against the profile's
  # declared target — a profile can say it targets Fedora and still be run on
  # Arch, and the entries that survive should reflect the machine, not the
  # aspiration.
  module Host
    extend self

    OS_RELEASE_PATH = "/etc/os-release"

    # Cached because the answer cannot change while Fluxion runs, and several
    # commands ask for it repeatedly — `generate` alone asks four times, each
    # re-reading and re-parsing `/etc/os-release`. Only the real file is
    # cached: specs pass an explicit path to describe a host they are not
    # running on, and caching those would leak one spec's fixture into the next.
    @@facts : HostFacts? = nil

    def facts(os_release_path : String = OS_RELEASE_PATH) : HostFacts
      return read_facts(os_release_path) unless os_release_path == OS_RELEASE_PATH
      @@facts ||= read_facts(os_release_path)
    end

    private def read_facts(os_release_path : String) : HostFacts
      release = read_os_release(os_release_path)
      id = release["ID"]?.try(&.strip.downcase)
      # A derivative Fluxion has no name for still says what it is built on:
      # ID_LIKE is how Artix or Nobara declare the base whose package manager
      # and package names they share.
      distribution = Distribution.from_config?(id) || distribution_from_id_like(release["ID_LIKE"]?)

      # Prefer the family implied by a recognised distribution; fall back to
      # ID_LIKE for the families that have no single base distribution.
      family = distribution.try(&.family) || family_from_id_like(release["ID_LIKE"]?)

      HostFacts.new(
        distribution: distribution,
        family: family,
        distribution_id: id,
        version: release["VERSION_ID"]?,
        codename: release["VERSION_CODENAME"]? || release["UBUNTU_CODENAME"]?,
        architecture: architecture,
        pretty_name: release["PRETTY_NAME"]?,
        hostname: hostname,
        gpus: Hardware.gpus,
        chassis: Hardware.chassis,
        virtualization: Hardware.virtualization,
        environment: ENV.to_h,
      )
    end

    # The short host name, which is what a profile author types into
    # `when: {hostname: ...}` — not the FQDN some resolvers hand back.
    def hostname : String?
      System.hostname.split('.').first.presence
    rescue RuntimeError
      nil
    end

    private def distribution_from_id_like(id_like : String?) : Distribution?
      return unless id_like
      id_like.split(/\s+/).each do |candidate|
        if distribution = Distribution.from_config?(candidate)
          return distribution
        end
      end
      nil
    end

    def architecture : Architecture?
      Architecture.from_config?(normalized_machine)
    end

    private def normalized_machine : String
      {% if flag?(:aarch64) %}
        "arm64"
      {% elsif flag?(:x86_64) %}
        "amd64"
      {% else %}
        `uname -m`.strip rescue ""
      {% end %}
    end

    private def family_from_id_like(id_like : String?) : OsFamily?
      return unless id_like
      id_like.split(/\s+/).each do |candidate|
        if family = OsFamily.from_config?(candidate)
          return family
        end
        if distribution = Distribution.from_config?(candidate)
          return distribution.family
        end
      end
      nil
    end

    # Parses the shell-fragment format `/etc/os-release` uses. An unreadable or
    # missing file yields an empty map rather than an error: a host Fluxion
    # cannot identify is a host where every `when` rule simply fails to match,
    # which is the safe outcome.
    def read_os_release(path : String = OS_RELEASE_PATH) : Hash(String, String)
      values = {} of String => String
      info = File.info?(path)
      return values unless info && info.file?

      begin
        File.each_line(path) do |line|
          entry = line.strip
          next if entry.empty? || entry.starts_with?('#')

          separator = entry.index('=')
          next unless separator && separator > 0

          key = entry[0, separator]
          values[key] = unquote(entry[(separator + 1)..])
        end
      rescue File::Error
        return {} of String => String
      end

      values
    end

    private def unquote(value : String) : String
      stripped = value.strip
      return stripped if stripped.size < 2

      first = stripped[0]
      return stripped unless (first == '"' || first == '\'') && stripped[-1] == first

      stripped[1..-2].gsub("\\\"", "\"").gsub("\\\\", "\\")
    end

    # PATH lookup for `when.commands` and `when.commandExists`. A name
    # containing a separator is refused rather than resolved: `when` asks
    # whether a command is available, not whether a specific file exists.
    # Deliberately uncached, though a probe sweep asks the same question once
    # per item. A process-wide cache was tried and reverted: PATH is ambient
    # state that a step can change by installing something, so the cache needs
    # invalidating mid-run, and as module-level state it leaked between spec
    # examples and broke four of them. The stat-per-PATH-entry it saves is
    # noise beside the subprocess each probe spawns anyway — see
    # `Executor::ProbeSweep`, which is where that cost actually went.
    def command_exists?(command : String) : Bool
      !resolve_command(command).nil?
    end

    # Where `command` would be found on `PATH`, or nil.
    #
    # One scan answering both questions: `ToolBroker` used to ask
    # `command_exists?` and then walk `PATH` itself, so the two could disagree —
    # and did, once the runner became substitutable.
    def resolve_command(command : String) : String?
      return if command.empty? || command.includes?('/') || command.includes?('\\')

      (ENV["PATH"]? || "").split(Process::PATH_DELIMITER).each do |directory|
        next if directory.empty?
        candidate = File.join(directory, command)
        info = File.info?(candidate)
        return candidate if info && info.file? && info.permissions.owner_execute?
      end
      nil
    end

    # The account whose home and groups Fluxion should act on.
    #
    # Under `sudo` the invoking user is what matters: installing a shell for
    # root when the user ran `sudo fluxion` is never what they meant.
    #
    # Otherwise it is whoever the process runs as, read from the account
    # database by uid. `USER` and `LOGNAME` are only what a login shell
    # happened to export: `docker exec --user`, a systemd service and a cron
    # job set neither, and this used to answer "" there — which went straight
    # into `usermod -aG docker ""` and `chsh -s /bin/zsh ""`. They remain the
    # fallback for a uid with no passwd entry. Still "" when nothing knows;
    # `require_target_user` is for callers that cannot proceed without one.
    def target_user(configured : String? = nil) : String
      return configured if configured && !configured.empty?

      if root?
        sudo_user = ENV["SUDO_USER"]?
        return sudo_user if sudo_user && SAFE_USERNAME.matches?(sudo_user)
      end

      account_name || ENV["USER"]?.presence || ENV["LOGNAME"]?.presence || ""
    end

    # `target_user`, or an error that says what to do — for the commands that
    # would otherwise be handed an empty user name.
    def require_target_user(configured : String? = nil) : String
      user = target_user(configured)
      return user unless user.empty?

      raise ExecutionError.new(
        "cannot tell which user to act on: uid #{effective_uid} has no passwd entry " \
        "and neither USER nor LOGNAME is set")
    end

    # The passwd entry for the effective uid, when there is one.
    def account_name : String?
      System::User.find_by?(id: effective_uid).try(&.username)
    rescue
      # A uid with no entry makes some libcs raise rather than answer nil.
      nil
    end

    SAFE_USERNAME = /\A[a-z_][a-z0-9_-]{0,31}\z/

    # HOME when it says something, otherwise the passwd entry. An empty HOME
    # is treated as unset: it would turn `~/bin` into `/bin`.
    def home : String
      ENV["HOME"]?.presence || Path.home.to_s
    rescue RuntimeError
      # `Path.home` raises a bare "getpwuid_r" error for a UID with no passwd
      # entry — a container started with an arbitrary `--user`.
      raise ConfigError.new("Cannot determine the home directory: HOME is not set " \
                            "and the current user has no passwd entry")
    end

    def root? : Bool
      LibCredentials.geteuid == 0
    end

    # As the decimal string `File::Info#owner_id` uses, so the two compare.
    def effective_uid : String
      LibCredentials.geteuid.to_s
    end
  end
end
