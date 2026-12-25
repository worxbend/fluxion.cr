module Fluxion::Executor
  # Cloned repositories, checked by origin and HEAD rather than mere presence.
  class GitRepoProbe < Probe
    def supports?(item : StepItem) : Bool
      item.item_type.git_repo?
    end

    READ_ENV = {"GIT_OPTIONAL_LOCKS" => "0"}

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      # Through the injected runner rather than `Host` directly: this probe is
      # handed a seam and consulting the real host anyway makes it answer from
      # a different machine than the one a spec is describing.
      return InstallationStatus::Unknown.new(item.key, "git is not on PATH") unless runner.command_exists?("git")

      destination = GitDestination.expand(item.key)
      unless Dir.exists?(File.join(destination, ".git"))
        return InstallationStatus::NotInstalled.new(item.key, occupied_reason(destination))
      end

      step = item.step.as?(GitRepoStep)
      repo = step.try(&.repos.find { |candidate| candidate.destination == item.key })
      return InstallationStatus::InstalledByProbe.new(item.key) unless repo

      origin = read(runner, destination, ["remote", "get-url", "origin"])
      if origin.success? && !GitDestination.same_remote?(origin.stdout, repo.url)
        return InstallationStatus::NotInstalled.new(item.key, "drifted: origin is #{origin.stdout.strip}")
      end

      # No commit at all is what a clone cut off before its fetch finished
      # leaves behind — absent for every purpose, and apply completes it.
      head = read(runner, destination, ["rev-parse", "--verify", "--quiet", "HEAD"])
      unless head.success?
        return InstallationStatus::NotInstalled.new(item.key, "drifted: the clone was never finished")
      end

      # A checkout at the wrong commit is not the configured item, so it counts
      # as absent rather than present-but-stale.
      actual = head.stdout.strip.downcase
      return InstallationStatus::InstalledByProbe.new(item.key, actual[0, 7]) if actual == repo.ref.downcase
      InstallationStatus::NotInstalled.new(item.key, "drifted: at #{actual[0, 7]}, want #{repo.ref[0, 7]}")
    end

    # Why there is no checkout, when something else is sitting there.
    private def occupied_reason(destination : String) : String?
      return unless File.exists?(destination)
      return if Dir.exists?(destination) && Dir.empty?(destination)
      "#{destination} exists and is not a git repository"
    end

    private def read(runner : ShellRunner, destination : String, arguments : Array(String)) : ProcessResult
      runner.run(Command.new(["git", "-C", destination] + arguments, env: READ_ENV, timeout: PROBE_TIMEOUT))
    end
  end

  # Git configuration keys, compared by value so drift is visible.
  class GitConfigProbe < Probe
    def supports?(item : StepItem) : Bool
      item.item_type.git_config?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      # Same guard as `GitRepoProbe`: without git there is no answer to give,
      # and "git is missing" is not the same claim as "the key is unset".
      return InstallationStatus::Unknown.new(item.key, "git is not on PATH") unless runner.command_exists?("git")

      scope, _, key = item.key.partition(':')
      return InstallationStatus::Unknown.new(item.key, "malformed git-config item key") if key.empty?

      step = item.step.as?(GitConfigStep)
      desired = step.try(&.entries[key]?)

      # From `/` for the scopes that are about no repository — see `GitScope`.
      working_dir = step.try { |config| GitScope.working_dir(config.scope) } || (scope == "local" ? nil : "/")
      # Every value, not `--get`'s last one: a key with two values whose last
      # happens to be the wanted one is not converged, the other is still in
      # effect for git.
      result = runner.run(Command.new(["git", "config", "--#{scope}", "--get-all", key],
        working_dir: working_dir, timeout: PROBE_TIMEOUT))
      unless result.success?
        # `git config --get-all` exits 1 for "that key is not set", which is a
        # real answer. Any other code — 128 when `--local` is used outside a work
        # tree — means the question was never answered, and reporting that as
        # absence would tell the user a key is missing that may well be set.
        return InstallationStatus::NotInstalled.new(item.key) if result.exit_code == 1
        return InstallationStatus::Unknown.new(item.key,
          "git config --#{scope} --get-all exited #{result.exit_code}")
      end

      values = result.stdout.chomp.split('\n').map(&.strip)
      current = values.last? || ""
      if values.size > 1
        return InstallationStatus::NotInstalled.new(item.key,
          "drifted: has #{values.size} values (#{values.join(", ")}), want #{desired || "one"}")
      end
      # Set to nothing is set: git answered, with an empty line.
      return InstallationStatus::InstalledByProbe.new(item.key, current.presence) if desired.nil? || current == desired
      InstallationStatus::NotInstalled.new(item.key, "drifted: is #{current.presence || "empty"}, want #{desired}")
    end
  end
end
