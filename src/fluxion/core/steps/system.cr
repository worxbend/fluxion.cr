module Fluxion
  # `type: user-groups` — add a user to supplementary groups.
  #
  # `usermod -aG` exits 0 while the running session still lacks the group, so
  # `docker ps` keeps saying permission denied until the user logs in again.
  # `logout_checkpoint?` and `checkpoint_message` were meant to stop the run
  # there; nothing reads them. The stop that does exist is the phase's
  # `restartPolicy: prompt-logout`, which is what the documentation points at.
  class UserGroupsStep < Step
    getter groups : Array(String)

    # Defaults to the invoking user; under sudo that means `SUDO_USER`, not root.
    getter user : String?

    getter? create_missing : Bool
    getter? logout_checkpoint : Bool
    getter checkpoint_message : String?

    def initialize(
      name : String,
      @groups : Array(String),
      @user : String? = nil,
      @create_missing : Bool = false,
      @logout_checkpoint : Bool = true,
      @checkpoint_message : String? = nil,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "user-groups"
    end

    def item_type : ItemType
      ItemType::UserGroup
    end

    def items : Array(ItemRef)
      @groups.map { |group| item(item_key(group), "user-group", group) }
    end

    def item_key(group : String) : String
      user = @user
      user ? "#{user}:#{group}" : group
    end

    # Inverse of `item_key`: splits "alice:docker" into {"alice", "docker"}.
    # A key with no user is all group, and a key with no group after the
    # separator falls back to the whole key.
    def self.split_item_key(item_key : String) : {String, String}
      user, _, group = item_key.rpartition(':')
      group = item_key if group.empty?
      {user, group}
    end

    def default_checkpoint_message : String
      "Log out and back in so the new group membership (#{@groups.join(", ")}) takes effect."
    end

    def summary : String
      "groups #{@groups.join(", ")}"
    end
  end

  # `type: system-setting` — timedatectl / hostnamectl / localectl.
  #
  # Every setting is probed with the matching `show --property` first, so only
  # what actually differs is applied and a rerun is a no-op.
  class SystemSettingStep < Step
    getter? local_rtc : Bool?
    getter? ntp : Bool?
    getter timezone : String?
    getter hostname : String?
    getter locale : Hash(String, String)

    def initialize(
      name : String,
      @local_rtc : Bool? = nil,
      @ntp : Bool? = nil,
      @timezone : String? = nil,
      @hostname : String? = nil,
      @locale : Hash(String, String) = {} of String => String,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "system-setting"
    end

    def item_type : ItemType
      ItemType::SystemSetting
    end

    def empty? : Bool
      @local_rtc.nil? && @ntp.nil? && @timezone.nil? && @hostname.nil? && @locale.empty?
    end

    # Fixed order, with locale keys sorted, so plans and fingerprints are stable.
    def item_keys : Array(String)
      keys = [] of String
      keys << "localRtc" unless @local_rtc.nil?
      keys << "ntp" unless @ntp.nil?
      keys << "timezone" if @timezone
      keys << "hostname" if @hostname
      @locale.keys.sort!.each { |key| keys << "locale:#{key}" }
      keys
    end

    def items : Array(ItemRef)
      item_keys.map { |key| item(key, "system-setting") }
    end

    # The item keys are the bare setting names — `timezone`, `hostname`,
    # `locale:LANG` — so moving the machine from `UTC` to `Europe/Warsaw`
    # produced an identical fingerprint and the completed phase was skipped
    # with the old zone still set.
    def content_digest : String?
      return if empty?
      inputs = [] of String
      @local_rtc.try { |value| inputs << "localRtc=#{value}" }
      @ntp.try { |value| inputs << "ntp=#{value}" }
      @timezone.try { |value| inputs << "timezone=#{value}" }
      @hostname.try { |value| inputs << "hostname=#{value}" }
      @locale.keys.sort!.each { |key| inputs << "locale:#{key}=#{@locale[key]}" }
      Step.digest_of(inputs)
    end

    # One setting's value.
    def item_digest(key : String) : String?
      value = case key
              when "localRtc" then @local_rtc
              when "ntp"      then @ntp
              when "timezone" then @timezone
              when "hostname" then @hostname
              else                 key.lchop?("locale:").try { |name| @locale[name]? }
              end
      return if value.nil?
      Step.digest_of(["#{key}=#{value}"])
    end

    def summary : String
      "host settings"
    end
  end
end
