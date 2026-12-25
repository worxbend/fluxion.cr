require "../spec_helper"

private ZEROS = "0" * 64

private def checksum(value : String) : Fluxion::Checksum
  Fluxion::Checksum.new(Fluxion::ChecksumAlgorithm::Sha256, value)
end

private def profile(*steps : Fluxion::Step) : Fluxion::Profile
  Fluxion::Profile.new("p", Fluxion::TargetOs.new(Fluxion::Distribution::Arch),
    [Fluxion::Phase.new("base", steps.to_a.map(&.as(Fluxion::Step)))])
end

private def rustup(sha : String = ZEROS) : Fluxion::ToolchainStep
  Fluxion::ToolchainStep.new("rustup", Fluxion::ToolchainKind::Rustup, "https://sh.rustup.test/", checksum(sha))
end

private def check(pin : Fluxion::Executor::Pin, current : String) : Fluxion::Executor::PinCheck
  Fluxion::Executor::PinCheck.new(pin, current)
end

private def digest_pin(step : String, pinned : String) : Fluxion::Executor::Pin
  Fluxion::Executor::Pin.new(step, "installer", Fluxion::Executor::Pin::Kind::Digest, "https://example.test/#{step}", pinned)
end

describe Fluxion::Executor::PinSurvey do
  it "finds the digest of every remote script a profile runs" do
    script = Fluxion::ShellScriptStep.new("scripts", [
      Fluxion::ShellScriptItem.new(name: "local", script: "/tmp/local.sh"),
      Fluxion::ShellScriptItem.new(name: "remote", url: "https://example.test/remote.sh", sha256: checksum("a" * 64)),
    ])
    survey = Fluxion::Executor::PinSurvey.new(Fluxion::Executor::FakeShellRunner.new)

    pins = survey.pins(profile(rustup, script))

    pins.map(&.url).should eq(["https://sh.rustup.test/", "https://example.test/remote.sh"])
    pins.map(&.pinned).should eq([ZEROS, "a" * 64])
  end

  it "reports what is served now against what is pinned" do
    transport = Fluxion::Executor::FakeHttpTransport.new.on("https://sh.rustup.test/", "new installer")
    survey = Fluxion::Executor::PinSurvey.new(Fluxion::Executor::FakeShellRunner.new, transport)

    result = survey.check(survey.pins(profile(rustup))).first

    result.changed?.should be_true
    result.current.should eq(Digest::SHA256.hexdigest("new installer"))
  end

  it "says a pin is current when the served bytes still match" do
    transport = Fluxion::Executor::FakeHttpTransport.new.on("https://sh.rustup.test/", "same")
    survey = Fluxion::Executor::PinSurvey.new(Fluxion::Executor::FakeShellRunner.new, transport)

    survey.check(survey.pins(profile(rustup(Digest::SHA256.hexdigest("same"))))).first.changed?.should be_false
  end

  it "reports an unreachable source as a problem, not as a change" do
    survey = Fluxion::Executor::PinSurvey.new(Fluxion::Executor::FakeShellRunner.new,
      Fluxion::Executor::FakeHttpTransport.new)

    result = survey.check(survey.pins(profile(rustup))).first

    result.changed?.should be_false
    result.problem.should_not be_nil
  end

  describe "--upgrade" do
    old_revision = "a" * 40
    new_revision = "b" * 40
    plugin_ref = "c" * 40
    new_plugin_ref = "d" * 40

    step = Fluxion::OhMyZshStep.new("omz", old_revision, checksum(ZEROS), "/home/me/.oh-my-zsh",
      addons: [Fluxion::OhMyZshAddon.new(Fluxion::OhMyZshAddon::Kind::Plugin, "sugg",
        "https://github.com/zsh-users/zsh-autosuggestions", plugin_ref)])

    it "leaves commits alone unless asked" do
      survey = Fluxion::Executor::PinSurvey.new(Fluxion::Executor::FakeShellRunner.new)
      survey.pins(profile(step)).map(&.kind).should eq([Fluxion::Executor::Pin::Kind::Digest])
    end

    it "moves the revision, the plugins, and the installer digest that goes with the new revision" do
      runner = Fluxion::Executor::FakeShellRunner.new
        .on("ohmyzsh/ohmyzsh HEAD", 0, "#{new_revision}\tHEAD\n")
        .on("zsh-autosuggestions HEAD", 0, "#{new_plugin_ref}\tHEAD\n")
      transport = Fluxion::Executor::FakeHttpTransport.new
        .on(Fluxion::Executor::OhMyZshExecutor::INSTALLER_URL % new_revision, "installer at b")
      survey = Fluxion::Executor::PinSurvey.new(runner, transport)

      checks = survey.check(survey.pins(profile(step), upgrade: true))

      checks.map(&.pin.subject).should eq(["revision", "installer", "plugin sugg"])
      checks.map(&.current).should eq([new_revision, Digest::SHA256.hexdigest("installer at b"), new_plugin_ref])
      # The old revision's installer was never asked for.
      transport.requested.should eq([Fluxion::Executor::OhMyZshExecutor::INSTALLER_URL % new_revision])
    end

    it "moves a git-repo checkout to what its upstream's default branch is at" do
      repos = Fluxion::GitRepoStep.new("tpm", [
        Fluxion::GitRepo.new("https://github.com/tmux-plugins/tpm", "~/.tmux/plugins/tpm", plugin_ref),
      ])
      runner = Fluxion::Executor::FakeShellRunner.new.on("tmux-plugins/tpm HEAD", 0, "#{new_plugin_ref}\tHEAD\n")
      survey = Fluxion::Executor::PinSurvey.new(runner, Fluxion::Executor::FakeHttpTransport.new)

      # A checkout is a commit somebody chose; nothing compares it with
      # upstream until they ask.
      survey.pins(profile(repos)).should be_empty

      result = survey.check(survey.pins(profile(repos), upgrade: true)).first
      # From `/`, so a repository around the working directory that git
      # cannot read is never what the answer depends on.
      runner.argv.first.first(3).should eq(["git", "-C", "/"])
      result.pin.subject.should eq("checkout ~/.tmux/plugins/tpm")
      result.pin.pinned.should eq(plugin_ref)
      result.current.should eq(new_plugin_ref)
      result.changed?.should be_true

      # And `--write` puts it where the old one stood.
      text = "repos:\n  - url: https://github.com/tmux-plugins/tpm\n    ref: #{plugin_ref} # TPM\n"
      rewritten, unplaced = Fluxion::Executor::PinRewrite.apply(text, [result])
      rewritten.should eq(text.sub(plugin_ref, new_plugin_ref))
      unplaced.should be_empty
    end

    it "refuses an answer that is not a commit" do
      runner = Fluxion::Executor::FakeShellRunner.new.default(Fluxion::ProcessResult.new(128, "fatal: repository not found"))
      survey = Fluxion::Executor::PinSurvey.new(runner, Fluxion::Executor::FakeHttpTransport.new)

      result = survey.check(survey.pins(profile(step), upgrade: true)).first
      result.problem.to_s.should contain("repository not found")
    end
  end
end

describe Fluxion::Executor::PinRewrite do
  it "replaces a digest where it stands and leaves the rest of the file alone" do
    text = "# my installers\nsteps:\n  - sha256: #{"a" * 64}  # rustup\n  - sha256: #{"b" * 64}\n"
    checks = [check(digest_pin("rustup", "a" * 64), "c" * 64), check(digest_pin("other", "b" * 64), "b" * 64)]

    rewritten, unplaced = Fluxion::Executor::PinRewrite.apply(text, checks)

    rewritten.should eq("# my installers\nsteps:\n  - sha256: #{"c" * 64}  # rustup\n  - sha256: #{"b" * 64}\n")
    unplaced.should be_empty
  end

  it "fills in several placeholder digests in the order their steps are declared" do
    text = "a: #{ZEROS}\nb: #{ZEROS}\n"
    checks = [check(digest_pin("first", ZEROS), "1" * 64), check(digest_pin("second", ZEROS), "2" * 64)]

    rewritten, unplaced = Fluxion::Executor::PinRewrite.apply(text, checks)

    rewritten.should eq("a: #{"1" * 64}\nb: #{"2" * 64}\n")
    unplaced.should be_empty
  end

  it "refuses to guess when a value occurs more often than it is pinned" do
    # A third occurrence — in a comment, in a step a `when` dropped — means
    # the order no longer says which is which.
    text = "a: #{ZEROS}\nb: #{ZEROS}\n# was #{ZEROS}\n"
    checks = [check(digest_pin("first", ZEROS), "1" * 64), check(digest_pin("second", ZEROS), "2" * 64)]

    rewritten, unplaced = Fluxion::Executor::PinRewrite.apply(text, checks)

    rewritten.should eq(text)
    unplaced.size.should eq(2)
  end

  # A composed profile: the base and an overlay are separate files.
  it "finds each digest in whichever file of the profile holds it" do
    base = "steps:\n  - sha256: #{"a" * 64}\n"
    overlay = "steps:\n  - sha256: #{"b" * 64}\n"
    checks = [check(digest_pin("rustup", "a" * 64), "c" * 64), check(digest_pin("sdkman", "b" * 64), "d" * 64)]

    rewritten, unplaced = Fluxion::Executor::PinRewrite.apply([base, overlay], checks)

    rewritten.should eq(["steps:\n  - sha256: #{"c" * 64}\n", "steps:\n  - sha256: #{"d" * 64}\n"])
    unplaced.should be_empty
  end

  it "does not match placeholders to pins by order across files" do
    # Overlays merge by name, so step order says nothing about file order.
    texts = ["a: #{ZEROS}\n", "b: #{ZEROS}\n"]
    checks = [check(digest_pin("first", ZEROS), "1" * 64), check(digest_pin("second", ZEROS), "2" * 64)]

    rewritten, unplaced = Fluxion::Executor::PinRewrite.apply(texts, checks)

    rewritten.should eq(texts)
    unplaced.size.should eq(2)
  end
end
