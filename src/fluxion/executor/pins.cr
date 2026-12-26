module Fluxion::Executor
  # One value in a profile that pins something fetched from the network.
  struct Pin
    enum Kind
      # The sha256 of the bytes served at `url`.
      Digest
      # The commit a git remote's default branch points at.
      Commit
    end

    getter step : String
    getter subject : String
    getter kind : Kind
    getter url : String
    getter pinned : String

    def initialize(@step : String, @subject : String, @kind : Kind, @url : String, @pinned : String)
    end
  end

  # What a pin's source says today.
  struct PinCheck
    getter pin : Pin
    # Nil when the source could not be asked; `problem` says why.
    getter current : String?
    getter problem : String?

    def initialize(@pin : Pin, @current : String? = nil, @problem : String? = nil)
    end

    def changed? : Bool
      current = @current
      !current.nil? && current != @pin.pinned
    end
  end

  # Finds the pins in a profile and asks their sources what they serve now.
  #
  # Pins are mandatory for everything Fluxion downloads and then runs, which
  # is only livable if computing one is a command rather than a chore: nobody
  # keeps fourteen installer digests current by piping curl into sha256sum.
  # This is what `fluxion pin` runs.
  class PinSurvey
    GIT_TIMEOUT = 30.seconds
    COMMIT      = /\A[0-9a-f]{40}\z/

    def initialize(@runner : ShellRunner, @transport : HttpTransport = SystemHttpTransport.new)
    end

    # Every pin in the profile, in the order its steps are declared — the
    # order `PinRewrite` relies on to tell two equal values apart.
    #
    # `upgrade` adds the commits: an oh-my-zsh revision, the plugin refs and a
    # `git-repo` checkout are deliberate choices that do not go stale by
    # themselves, so they are only compared with upstream when the user asks
    # to move them.
    def pins(profile : Profile, upgrade : Bool = false) : Array(Pin)
      profile.steps.flat_map { |step| pins_of(step, upgrade) }
    end

    private def pins_of(step : Step, upgrade : Bool) : Array(Pin)
      case step
      when ToolchainStep
        [Pin.new(step.name, "installer", Pin::Kind::Digest, step.install_script_url, step.sha256.value)]
      when ShellScriptStep
        step.scripts.compact_map { |script| script_pin(step, script) }
      when OhMyZshStep
        oh_my_zsh_pins(step, upgrade)
      when GitRepoStep
        upgrade ? git_repo_pins(step) : [] of Pin
      else
        [] of Pin
      end
    end

    private def script_pin(step : Step, script : ShellScriptItem) : Pin?
      url = script.url
      digest = script.sha256
      return unless url && digest
      Pin.new(step.name, "script #{script.name}", Pin::Kind::Digest, url, digest.value)
    end

    # The revision before the digest, as the profile writes them, and because
    # the digest that goes with a moved revision is the moved one's.
    private def oh_my_zsh_pins(step : OhMyZshStep, upgrade : Bool) : Array(Pin)
      pins = [] of Pin
      pins << Pin.new(step.name, "revision", Pin::Kind::Commit, OhMyZshExecutor::REPOSITORY, step.revision) if upgrade
      pins << Pin.new(step.name, "installer", Pin::Kind::Digest, OhMyZshExecutor.installer_url(step), step.sha256.value)
      return pins unless upgrade

      pins + step.addons.map do |addon|
        Pin.new(step.name, "#{addon.kind.to_s.downcase} #{addon.name}", Pin::Kind::Commit, addon.url, addon.ref)
      end
    end

    # This is the whole of following upstream for a `git-repo` checkout: the
    # profile always names a commit, and moving it is a reviewed edit rather
    # than something `apply` does behind the user's back.
    private def git_repo_pins(step : GitRepoStep) : Array(Pin)
      step.repos.map do |repo|
        Pin.new(step.name, "checkout #{repo.destination}", Pin::Kind::Commit, repo.url, repo.ref)
      end
    end

    def check(pins : Array(Pin)) : Array(PinCheck)
      moved = {} of String => String
      pins.map do |pin|
        result = check(retarget(pin, moved))
        current = result.current
        moved[pin.step] = current if current && pin.kind.commit? && pin.subject == "revision"
        result
      end
    end

    # An oh-my-zsh installer lives at a URL that names the revision, so when
    # the revision moves the digest to pin is the new revision's installer.
    private def retarget(pin : Pin, moved : Hash(String, String)) : Pin
      revision = moved[pin.step]?
      return pin unless revision && pin.kind.digest? && pin.url.starts_with?(OhMyZshExecutor::RAW_PREFIX)
      Pin.new(pin.step, pin.subject, pin.kind, OhMyZshExecutor::INSTALLER_URL % revision, pin.pinned)
    end

    def check(pin : Pin) : PinCheck
      current = pin.kind.digest? ? digest(pin.url) : head(pin.url)
      PinCheck.new(pin, current)
    rescue error : Error
      PinCheck.new(pin, problem: error.message || error.class.name)
    end

    # The sha256 of what `url` serves. Downloaded under the same ceiling and
    # the same HTTPS-only rules as the run that will verify it.
    def digest(url : String) : String
      path = File.tempfile("fluxion-pin", &.itself).path
      begin
        Downloader.new(Downloader::MAX_SCRIPT_BYTES, @transport).download(url, path)
      ensure
        File.delete(path) rescue nil
      end
    end

    # The commit the remote's default branch is at.
    #
    # Asked from `/`: `ls-remote` with a URL needs no repository, but git
    # looks for one around the working directory all the same and gives up on
    # one it cannot read — a worktree whose main checkout is not mounted, as
    # in a container — before it has asked the remote anything.
    def head(url : String) : String
      result = @runner.run(Command.new(
        ["git", "-C", "/", "-c", "protocol.file.allow=never", "ls-remote", "--", url, "HEAD"],
        env: {"GIT_TERMINAL_PROMPT" => "0"}, timeout: GIT_TIMEOUT))
      commit = result.stdout.split(/\s+/).first?.try(&.downcase)
      return commit if result.success? && commit && commit.matches?(COMMIT)

      raise ExecutionError.new("could not read HEAD of #{PublicUrl.from(url)}: " \
                               "#{result.detail.lines.last? || "git ls-remote exited #{result.exit_code}"}")
    end
  end

  # Writes moved pins back into the profile's own text.
  #
  # The file is edited as text, not re-serialised: a profile is written by
  # hand, and a rewrite that reflowed it or dropped its comments to change
  # one digest would not be used twice.
  module PinRewrite
    extend self

    # The text with every changed pin replaced, and the checks that could not
    # be placed.
    #
    # A pinned value is its own address: a digest or a commit occurs once in
    # a file, at the pin. The exception is a placeholder — a new step written
    # with sixty-four zeros for `fluxion pin --write` to fill in, twice — and
    # then the occurrences are matched to the pins in order, which is only
    # sound while there are exactly as many of one as of the other.
    def apply(text : String, checks : Array(PinCheck)) : {String, Array(PinCheck)}
      texts, unplaced = apply([text], checks)
      {texts.first, unplaced}
    end

    # The same over the several files a composed profile is read from, in the
    # order they were read. A value is looked for in all of them.
    #
    # Matching repeated occurrences to pins by order is only sound inside one
    # file: overlays are merged by name, so the order of steps in the profile
    # says nothing about the order of files. A repeated value spread over
    # more than one file is therefore left unplaced.
    def apply(texts : Array(String), checks : Array(PinCheck)) : {Array(String), Array(PinCheck)}
      texts = texts.dup
      unplaced = [] of PinCheck
      checks.select(&.changed?).group_by(&.pin.pinned).each do |pinned, group|
        sharing = checks.select { |check| check.pin.pinned == pinned }
        holders = texts.each_index.select { |index| texts[index].includes?(pinned) }.to_a
        found = holders.sum { |index| texts[index].scan(pinned).size }
        unless found == sharing.size && (holders.size == 1 || sharing.size == 1)
          unplaced.concat(group)
          next
        end
        holders.each { |index| texts[index] = replace_in_order(texts[index], pinned, sharing) }
      end
      {texts, unplaced}
    end

    private def replace_in_order(text : String, pinned : String, checks : Array(PinCheck)) : String
      replacements = checks.map { |check| check.current || pinned }
      index = -1
      text.gsub(pinned) { replacements[index += 1] }
    end
  end
end
