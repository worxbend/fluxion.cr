module Fluxion::CLI
  # `fluxion pin` — compute, check and refresh the pins a profile carries.
  #
  # Three uses, one for each moment a pin is needed:
  #
  #     fluxion pin https://sh.rustup.rs      # writing a new step: what is the digest?
  #     fluxion pin -c profile.yaml           # has any installer changed upstream?
  #     fluxion pin -c profile.yaml --write   # I have read the changes; re-pin
  #
  # `--upgrade` also moves the commits (oh-my-zsh, its plugins, and `git-repo`
  # checkouts) to what upstream's default branch is at now.
  #
  # It never runs what it fetches, and it does not decide the new script is
  # fine: it reports what changed, and writing the new digest is the user
  # saying they looked.
  class PinCommand < Command
    # Exit code when a pin is out of date and was not rewritten, so a
    # scheduled check can tell "something moved" from "all current" — and,
    # being the code `diff --exit-code` answers with rather than 1, from a
    # crash.
    OUT_OF_DATE = ExitCode::ChangesPending

    # Replaced by a spec with a `FakeHttpTransport`.
    property transport : Executor::HttpTransport = Executor::SystemHttpTransport.new

    @write = false
    @upgrade = false

    def name : String
      "pin"
    end

    def summary : String
      "Compute or refresh the sha256 and commit pins of remote scripts"
    end

    def usage : String
      "fluxion pin [URL...] | fluxion pin [-c FILE] [--write] [--upgrade]"
    end

    def register(parser : OptionParser) : Nil
      parser.on("--write", "Rewrite the pins that changed, in the profile file") { @write = true }
      parser.on("--upgrade", "Also move oh-my-zsh, plugin and git-repo commits to upstream HEAD") { @upgrade = true }
    end

    def run(arguments : Array(String)) : ExitCode
      urls = parse(arguments)
      survey = Executor::PinSurvey.new(deps.runner, @transport)
      return print_digests(survey, urls) unless urls.empty?

      loaded = load_composed
      checks = survey.check(survey.pins(loaded.profile, @upgrade))
      checks.each { |check| report(check) }
      puts

      return summarize(checks) unless @write
      rewrite(profile_files(loaded.composition), checks)
    end

    # The profile with what it was composed from, since a pin may sit in any
    # of the files: the base, an overlay given with `-c`, an include.
    private def load_composed : Config::Loaded
      loaded = Config::Loader.load_composed(@globals.resolved_config_paths, deps.host_facts)
      errors = loaded.diagnostics.select(&.error?)
      raise ValidationError.new(loaded.diagnostics) unless errors.empty?
      loaded
    rescue error : ValidationError
      raise Failure.configuration(error.message || "Config validation failed")
    end

    # The files the profile was read from, each once and as the real file: a
    # profile reached through a symlink is rewritten where it lives, not by
    # replacing the link. A member's label is its path, with the document's
    # number after it when the file holds several.
    private def profile_files(composition : Config::Composition) : Array(String)
      composition.members.reject(&.skipped).map do |member|
        path = File.file?(member.label) ? member.label : member.label.sub(/#\d+\z/, "")
        File.realpath(path)
      end.uniq!
    end

    # Ready to paste under the step's `installScriptUrl:` or `url:`.
    private def print_digests(survey : Executor::PinSurvey, urls : Array(String)) : ExitCode
      urls.each do |url|
        puts "#{Style.dim("# #{PublicUrl.from(url)}")}"
        puts "sha256: #{survey.digest(url)}"
      end
      ExitCode::Success
    end

    private def report(check : Executor::PinCheck) : Nil
      pin = check.pin
      heading = "#{Style.cyan(pin.step)} #{Style.dim(pin.subject)}"

      if problem = check.problem
        puts "#{heading}  #{Style.red("could not check")}"
        puts "    #{PublicUrl.from(pin.url)}"
        return puts "    #{Style.red(problem)}"
      end
      return puts "#{heading}  #{Style.green("current")}" unless check.changed?

      label = pin.kind.digest? ? "sha256" : "commit"
      puts "#{heading}  #{Style.bold_yellow("changed")}"
      puts "    #{PublicUrl.from(pin.url)}"
      puts "    pinned #{label}: #{pin.pinned}"
      puts "    served #{label}: #{check.current}"
    end

    private def summarize(checks : Array(Executor::PinCheck)) : ExitCode
      changed = checks.count(&.changed?)
      failed = checks.count { |check| !check.problem.nil? }
      puts "#{Text.pluralize(checks.size, "pin")} checked: #{changed} changed, #{failed} could not be checked"
      return ExitCode::ExternalDependencyError if failed > 0
      return ExitCode::Success if changed == 0

      config = @globals.resolved_config_paths.flat_map { |path| ["-c", path] }
      puts "Read what changed upstream, then: #{Process.quote(["fluxion", "pin"] + config + ["--write"])}"
      OUT_OF_DATE
    end

    private def rewrite(paths : Array(String), checks : Array(Executor::PinCheck)) : ExitCode
      originals = paths.map { |path| File.read(path) }
      texts, unplaced = Executor::PinRewrite.apply(originals, checks)
      written = checks.count(&.changed?) - unplaced.size

      changed = paths.zip(originals, texts).select { |_, before, after| before != after }
      changed.each { |path, _, after| AtomicFile.write(path, after) }
      where = changed.empty? ? paths.first : changed.map(&.first).join(", ")
      puts "#{Text.pluralize(written, "pin")} rewritten in #{where}"

      unplaced.each do |check|
        @error_output.puts Style.red(
          "#{check.pin.step} #{check.pin.subject}: #{check.pin.pinned} appears in the profile a different number " \
          "of times than it is pinned, so it was left alone; set it to #{check.current} by hand")
      end

      failed = checks.any? { |check| !check.problem.nil? }
      failed || !unplaced.empty? ? ExitCode::ExternalDependencyError : ExitCode::Success
    end
  end
end
