require "../spec_helper"

# `git-repo` against a fake runner: which commands a destination in a given
# state gets, and which it must never get. What those commands do to a real
# repository is the e2e scenarios' business (git-repo-pinned, git-repo-refuses).
private COMMIT = "a" * 40
private OTHER  = "b" * 40
private URL    = "https://github.com/a/b.git"

private def with_parent(& : String ->) : Nil
  directory = File.tempname("fluxion-git-repo-spec")
  Dir.mkdir_p(directory)
  begin
    yield directory
  ensure
    FileUtils.rm_rf(directory)
  end
end

private def repo_step(destination : String, depth : Int32? = nil) : Fluxion::GitRepoStep
  Fluxion::GitRepoStep.new("repos", [Fluxion::GitRepo.new(URL, destination, COMMIT, depth)])
end

private def run(step : Fluxion::GitRepoStep, runner : Fluxion::Executor::FakeShellRunner) : Fluxion::StepResult
  executor = Fluxion::Executor::GitRepoExecutor.new
  executor.execute(step, executor.items(step).first, runner) { }
end

private def probe(step : Fluxion::GitRepoStep, runner : Fluxion::Executor::FakeShellRunner) : Fluxion::InstallationStatus
  item = Fluxion::Executor::GitRepoExecutor.new.items(step).first
  Fluxion::Executor::GitRepoProbe.new.probe(item, runner)
end

# A runner describing an existing checkout.
private def checkout(origin : String = URL, head : String? = COMMIT, status : String = "") : Fluxion::Executor::FakeShellRunner
  runner = Fluxion::Executor::FakeShellRunner.new.available("git")
    .on("remote get-url origin", 0, "#{origin}\n")
    .on("status --porcelain", 0, status)
  head ? runner.on("rev-parse", 0, "#{head}\n") : runner.on("rev-parse", 1, "")
end

private def existing(parent : String) : String
  destination = File.join(parent, "repo")
  Dir.mkdir_p(File.join(destination, ".git"))
  destination
end

describe Fluxion::Executor::GitRepoExecutor do
  it "previews a clone that fetches the exact commit rather than a branch" do
    # The pin stays reachable even after the upstream default branch has moved
    # past a shallow depth.
    step = repo_step("/tmp/fluxion-spec-repo", depth: 1)
    executor = Fluxion::Executor::GitRepoExecutor.new

    argv = executor.commands(step, executor.items(step).first).map(&.argv)

    argv.map { |command| command.find!(&.in?("init", "remote", "fetch", "checkout")) }
      .should eq(%w[init remote fetch checkout])
    argv[2].should contain("--depth")
    argv[2].last.should eq(COMMIT)
    argv[3].should eq(["git", "-C", "/tmp/fluxion-spec-repo", "checkout", "--detach", "FETCH_HEAD"])
  end

  describe "with nothing at the destination" do
    it "builds the clone beside the destination, not in it" do
      # Built in place, an interrupted fetch left a repository with no commit
      # that every later run refused.
      with_parent do |parent|
        destination = File.join(parent, "plugins", "repo")
        runner = Fluxion::Executor::FakeShellRunner.new

        run(repo_step(destination), runner)

        staging = runner.argv.first.last
        staging.should start_with("#{destination}.fluxion-")
        runner.argv.flatten.should_not contain(destination)
      end
    end

    it "leaves nothing behind when the fetch fails" do
      with_parent do |parent|
        destination = File.join(parent, "repo")
        # `git init` is faked, so make the staging directory it would have.
        runner = StagingRunner.new.on("fetch", 128, "fatal: unable to access")

        run(repo_step(destination), runner).should be_a(Fluxion::StepResult::Failure)

        Dir.children(parent).should be_empty
      end
    end

    it "moves a finished clone into place, over an empty directory if need be" do
      with_parent do |parent|
        destination = File.join(parent, "repo")
        Dir.mkdir_p(destination)

        run(repo_step(destination), StagingRunner.new).should be_a(Fluxion::StepResult::Success)

        Dir.children(parent).should eq(["repo"])
        File.exists?(File.join(destination, "cloned")).should be_true
      end
    end

    it "refuses a directory that holds something else" do
      with_parent do |parent|
        destination = File.join(parent, "repo")
        Dir.mkdir_p(destination)
        File.write(File.join(destination, "notes.txt"), "mine")
        runner = Fluxion::Executor::FakeShellRunner.new

        result = run(repo_step(destination), runner)

        result.as(Fluxion::StepResult::Failure).error_message.should contain("exists and is not a git repository")
        runner.commands.should be_empty
      end
    end
  end

  describe "with a checkout already there" do
    it "leaves one at the pinned commit alone" do
      with_parent do |parent|
        runner = checkout

        run(repo_step(existing(parent)), runner).should be_a(Fluxion::StepResult::Success)

        runner.ran?("fetch").should be_false
        runner.ran?("checkout").should be_false
      end
    end

    it "moves a clean one at another commit to the pin" do
      # Bumping `ref` in the profile is the edit this kind exists for; it used
      # to fail with "HEAD does not match" until the directory was deleted.
      with_parent do |parent|
        destination = existing(parent)
        runner = checkout(head: OTHER)

        run(repo_step(destination), runner).should be_a(Fluxion::StepResult::Success)

        runner.argv.last(2).should eq([
          ["git", "-c", "protocol.file.allow=never", "-C", destination, "fetch", "origin", COMMIT],
          ["git", "-C", destination, "checkout", "--detach", "FETCH_HEAD"],
        ])
      end
    end

    it "refuses to move one with uncommitted changes" do
      with_parent do |parent|
        runner = checkout(head: OTHER, status: " M tpm\n")

        result = run(repo_step(existing(parent)), runner)

        result.as(Fluxion::StepResult::Failure).error_message.should contain("has uncommitted changes")
        runner.ran?("fetch").should be_false
        runner.ran?("checkout").should be_false
      end
    end

    it "refuses a clone of another repository, naming both" do
      with_parent do |parent|
        runner = checkout(origin: "https://evil.test/x.git")

        message = run(repo_step(existing(parent)), runner).as(Fluxion::StepResult::Failure).error_message

        message.should contain("its origin is https://evil.test/x.git")
        message.should contain(URL)
        runner.ran?("fetch").should be_false
      end
    end

    it "takes the same origin with or without .git" do
      with_parent do |parent|
        run(repo_step(existing(parent)), checkout(origin: "https://github.com/a/b"))
          .should be_a(Fluxion::StepResult::Success)
      end
    end

    it "finishes a clone that was interrupted before it had a commit" do
      with_parent do |parent|
        destination = existing(parent)
        runner = checkout(head: nil)

        run(repo_step(destination), runner).should be_a(Fluxion::StepResult::Success)

        runner.ran?("fetch origin #{COMMIT}").should be_true
        runner.ran?("checkout --detach FETCH_HEAD").should be_true
      end
    end
  end
end

describe Fluxion::Executor::GitRepoProbe do
  it "names both commits when the checkout is at another one" do
    with_parent do |parent|
      probe(repo_step(existing(parent)), checkout(head: OTHER))
        .to_s.should eq("drifted: at bbbbbbb, want aaaaaaa")
    end
  end

  it "calls an interrupted clone unfinished rather than unknown" do
    with_parent do |parent|
      probe(repo_step(existing(parent)), checkout(head: nil))
        .to_s.should eq("drifted: the clone was never finished")
    end
  end

  it "reports a clone of another repository" do
    with_parent do |parent|
      probe(repo_step(existing(parent)), checkout(origin: "https://evil.test/x.git"))
        .to_s.should eq("drifted: origin is https://evil.test/x.git")
    end
  end

  it "expands the destination the way the executor does" do
    # It expanded only `~`, so a `${VAR}` destination was looked for under its
    # literal name and a checkout that was there read as missing.
    with_parent do |parent|
      existing(parent)
      ENV["FLUXION_SPEC_REPOS"] = parent
      begin
        probe(repo_step("${FLUXION_SPEC_REPOS}/repo"), checkout)
          .should be_a(Fluxion::InstallationStatus::InstalledByProbe)
      ensure
        ENV.delete("FLUXION_SPEC_REPOS")
      end
    end
  end
end

# Does what a faked `git init` cannot: makes the directory, so the rename and
# the clean-up have something real to act on.
private class StagingRunner < Fluxion::Executor::FakeShellRunner
  def run(command : Fluxion::Executor::Command, &sink : String ->) : Fluxion::ProcessResult
    if command.argv[1]? == "init"
      Dir.mkdir_p(command.argv.last)
      File.write(File.join(command.argv.last, "cloned"), "")
    end
    super(command) { |line| sink.call(line) }
  end
end
