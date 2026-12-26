module Fluxion
  # Where a git setting is written.
  enum GitConfigScope
    Global
    System
    Local

    def self.from_config?(value : String?) : self?
      return unless value
      case value.strip.downcase
      when "global" then Global
      when "system" then System
      when "local"  then Local
      end
    end

    def flag : String
      "--#{config_name}"
    end

    # `system` writes /etc/gitconfig.
    def privileged? : Bool
      system?
    end

    def config_name : String
      to_s.downcase
    end

    def to_s(io : IO) : Nil
      io << config_name
    end
  end

  # `type: git-config` — set git configuration.
  #
  # Each key is set and probed individually so a key that already holds the
  # desired value is left alone and `diff` can report drift per key.
  class GitConfigStep < Step
    getter scope : GitConfigScope
    getter entries : Hash(String, String)

    def initialize(
      name : String,
      @entries : Hash(String, String),
      @scope : GitConfigScope = GitConfigScope::Global,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "git-config"
    end

    def item_type : ItemType
      ItemType::GitConfig
    end

    def required_commands : Array(String)
      ["git"]
    end

    # Sorted so plans, state, and fingerprints do not depend on YAML ordering.
    def sorted_keys : Array(String)
      @entries.keys.sort!
    end

    def items : Array(ItemRef)
      sorted_keys.map { |key| item(item_key(key), "git-config", key) }
    end

    def item_key(key : String) : String
      "#{@scope}:#{key}"
    end

    # An item key is `global:user.email` — the setting's name, never the value
    # it is being set to. Correcting a mistyped address therefore changed
    # nothing the phase fingerprint could see, so a completed phase stayed
    # completed and the old address stayed in `~/.gitconfig`.
    #
    # Each entry carries its role for the reason `DelegatedConfig` documents:
    # the digest sees one flat list, so an unlabelled value could be read as
    # the scope beside it.
    def content_digest : String?
      return if @entries.empty?
      inputs = ["scope=#{@scope}"]
      sorted_keys.each { |key| inputs << "entry=#{key}=#{@entries[key]}" }
      Step.digest_of(inputs)
    end

    # One key's value, so correcting one address does not call the other
    # keys of the step outdated.
    def item_digest(key : String) : String?
      name = sorted_keys.find { |candidate| item_key(candidate) == key }
      return unless name
      Step.digest_of(["scope=#{@scope}", "entry=#{name}=#{@entries[name]}"])
    end

    def summary : String
      "#{@entries.size} git config entr#{@entries.size == 1 ? "y" : "ies"}"
    end
  end

  # One repository inside a `git-repo` step.
  #
  # `ref` is a full commit rather than a branch or tag on purpose: a bootstrap
  # profile that installs different code on different days is not reproducible,
  # and a moving tag is indistinguishable from a compromised one.
  struct GitRepo
    COMMIT_PATTERN = /\A[0-9a-fA-F]{40}\z/

    getter url : String

    # Supports shell-style `${VAR:-default}` and `~` so paths can be copied
    # straight out of an existing shell script.
    getter destination : String

    getter ref : String
    getter depth : Int32?
    getter? submodules : Bool

    def initialize(@url : String, @destination : String, ref : String, @depth : Int32? = nil, @submodules : Bool = false)
      @ref = ref.downcase
    end

    def self.commit?(ref : String) : Bool
      ref.matches?(COMMIT_PATTERN)
    end
  end

  # `type: git-repo` — clone repositories that are not packaged.
  class GitRepoStep < Step
    getter repos : Array(GitRepo)

    def initialize(
      name : String,
      @repos : Array(GitRepo),
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "git-repo"
    end

    def item_type : ItemType
      ItemType::GitRepo
    end

    def required_commands : Array(String)
      ["git"]
    end

    def items : Array(ItemRef)
      @repos.map { |repo| item(repo.destination, "git-repo") }
    end

    # An item key is the destination directory — where the clone lands, not
    # what is meant to be in it. Bumping the pinned `ref` is the one edit this
    # kind exists for, and it left the phase fingerprint identical, so a
    # completed phase was skipped and the old commit stayed checked out.
    def content_digest : String?
      return if @repos.empty?
      inputs = [] of String
      @repos.each do |repo|
        inputs << "url=#{repo.url}"
        inputs << "destination=#{repo.destination}"
        inputs << "ref=#{repo.ref}"
        inputs << "depth=#{repo.depth}"
        inputs << "submodules=#{repo.submodules?}"
      end
      Step.digest_of(inputs)
    end

    # One repository's pin: moving it is about that clone and no other.
    def item_digest(key : String) : String?
      repo = @repos.find { |candidate| candidate.destination == key }
      return unless repo
      Step.digest_of(["url=#{repo.url}", "ref=#{repo.ref}", "depth=#{repo.depth}",
                      "submodules=#{repo.submodules?}"])
    end

    def summary : String
      "#{@repos.size} repositor#{@repos.size == 1 ? "y" : "ies"}"
    end
  end
end
