module Fluxion::CLI
  # `fluxion doctor` — is this host ready to run this profile?
  #
  # Answers before a run rather than during one. A missing `flatpak` discovered
  # halfway through an apply has already left the machine half-configured; the
  # same finding up front costs nothing.
  class DoctorCommand < Command
    def name : String
      "doctor"
    end

    def summary : String
      "Check host readiness for a profile"
    end

    def usage : String
      "fluxion doctor [-c FILE] [--format text|json]"
    end

    # Kept as names inside the command so the checks below read as they
    # always have.
    alias Check = DoctorCheck
    alias Level = DoctorCheck::Level

    @profile_name : String?
    @format = Format::Text

    def register(parser : OptionParser) : Nil
      parser.on("--profile=NAME", "State name [default: the profile's metadata.name]") { |value| @profile_name = value }
      format_option(parser, [Format::Text, Format::Json]) { |value| @format = value }
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      checks = [] of Check

      profile = begin
        loaded = load_profile
        checks << Check.new(Level::Pass, "config file", "loaded #{loaded.name}")
        loaded
      rescue error : Failure | ConfigError
        checks << Check.new(Level::Fail, "config file", error.message || "could not be loaded")
        nil
      end

      checks.concat(host_checks)
      checks.concat(privilege_checks)
      checks.concat(state_checks)
      checks.concat(package_manager_checks)
      checks.concat(environment_checks)
      profile.try { |config| checks.concat(profile_checks(config)) }

      failures = checks.count(&.level.fail?)
      if @format.json?
        render_json(checks)
        return failures.zero? ? ExitCode::Success : ExitCode::ExternalDependencyError
      end

      width = checks.max_of(&.name.size)
      checks.each { |check| puts render(check, width) }
      return ExitCode::Success if failures.zero?

      puts
      raise Failure.external("Doctor found #{Text.pluralize(failures, "failing check")}")
    end

    private def render(check : Check, width : Int32) : String
      label = case check.level
              in Level::Pass then Style.green("pass")
              in Level::Warn then Style.yellow("warn")
              in Level::Fail then Style.red("fail")
              end

      line = "[#{label}] #{Style.pad(check.name, width)}  #{Style.dim(check.detail)}"
      hint = check.hint
      hint ? "#{line}\n       #{" " * width}  #{hint}" : line
    end

    private def render_json(checks : Array(Check)) : Nil
      puts({
        "ok"     => checks.none?(&.level.fail?),
        "checks" => checks.map do |check|
          {"level" => check.level.label, "name" => check.name, "detail" => check.detail, "hint" => check.hint}
        end,
      }.to_json)
    end

    private def host_checks : Array(Check)
      checks = [] of Check
      facts = deps.host_facts

      if facts.distribution
        checks << Check.new(Level::Pass, "host os", facts.to_s)
      else
        # Not fatal: a profile may declare nothing that depends on the
        # distribution, and refusing to run on an unrecognised host would be
        # worse than saying so.
        checks << Check.new(Level::Warn, "host os",
          "unrecognised#{facts.distribution_id.try { |id| ": #{id}" }}")
      end

      # The values `when` guards see, so a skipped step can be explained from
      # the same report that says whether the machine is ready.
      FactsCommand.rows(facts).each do |row|
        next if row.matcher.in?("distribution", "os", "version", "codename", "architecture")
        detail = row.values.empty? ? "not detected" : row.values.join(", ")
        checks << Check.new(row.values.empty? ? Level::Warn : Level::Pass, "host #{row.matcher}", detail)
      end

      if Host.root?
        checks << Check.warn("user", "running as root",
          "apply refuses to run as root: run it as your own user and it asks sudo itself, " \
          "or pass --allow-root to apply the profile to root's own account.")
      end
      checks
    end

    # Says now what `apply` would find out before its first step: can this
    # account get root from here, and will it be asked for a password. Never
    # prompts — it asks sudo the same non-interactive question `apply` asks
    # first, and describes what `apply` would do next.
    private def privilege_checks : Array(Check)
      [sudo_check]
    end

    private def sudo_check : Check
      sudo = deps.sudo
      return Check.pass("sudo", "not needed: running as root") if Host.root?
      unless sudo.installed?
        return Check.warn("sudo", "not installed; steps that need root will fail")
      end
      return Check.pass("sudo", "ready, no password needed right now") if sudo.ready?
      return Check.pass("sudo", "apply will ask for your password once, on this terminal") if sudo.terminal?
      return Check.pass("sudo", "apply will get the password from SUDO_ASKPASS") if sudo.askpass?

      Check.warn("sudo",
        "needs a password, and there is no terminal and no SUDO_ASKPASS: " \
        "an apply with steps that need root stops with exit 77 before changing anything",
        "Run 'fluxion apply' from a terminal, or set SUDO_ASKPASS.")
    end

    # pacman's own state, on the hosts that have one.
    private def package_manager_checks : Array(Check)
      return [] of Check unless deps.host_facts.family.try(&.arch?)
      PacmanReadiness.new(deps.system_root).checks
    end

    private def environment_checks : Array(Check)
      readiness = HostReadiness.new(deps.runner, deps.reachable)
      mirrorlist = File.join(deps.system_root, HostReadiness::MIRRORLIST)
      readiness.disk(["/", Host.home]) + [readiness.network(mirrorlist)]
    end

    private def state_checks : Array(Check)
      store = deps.store
      directory = store.root

      if Dir.exists?(directory)
        info = File.info(directory)
        if info.permissions.group_write? || info.permissions.other_write?
          # A writable state directory would let someone else make Fluxion skip
          # work that was never done.
          return [Check.fail("state directory", "#{directory} is writable by another account",
            "Fix it with: chmod 700 #{directory}")]
        end
        return [Check.new(Level::Pass, "state directory", directory)]
      end

      # Missing parents are not worth a warning: the first apply creates the
      # whole path, and on a fresh account `~/.local/share` is routinely absent.
      [Check.new(Level::Pass, "state directory", "#{directory} (will be created)")]
    end

    # Existence only. What is inside belongs to the tool that reads it, and
    # `doctor` answers "can this host run this profile" before a run rather
    # than validating someone else's schema.
    private def delegated_check(step : Step, config : String) : Check
      info = File.info?(config)
      unless info
        # A warning, not a failure. A delegated config is routinely produced by
        # an earlier phase of the same run — `dotfiles-apply` pointing at a
        # repo that `git-repo` clones is the shipped example — and `doctor` is
        # the command you run on the fresh machine before any of that has
        # happened. `lint` already takes this position one screen away.
        return Check.new(Level::Warn, "#{step.kind} config", "#{config} does not exist yet")
      end

      # Existing but not a regular file is unambiguous.
      return Check.new(Level::Fail, "#{step.kind} config", "#{config} is not a regular file") unless info.file?
      Check.new(Level::Pass, "#{step.kind} config", config)
    end

    # The declared target against the machine: a failure when a selected step
    # would install with a package manager this host does not have, a warning
    # when the two merely differ and every such step is guarded away.
    private def target_check(profile : Profile) : Check
      host = deps.host_facts
      foreign = profile.steps_foreign_to(host)
      unless foreign.empty?
        return Check.new(Level::Fail, "target os",
          "#{profile.target}, but this host is #{host}: #{foreign.map(&.name).join(", ")} cannot run here")
      end
      return Check.new(Level::Pass, "target os", profile.target.to_s) unless profile.target.differs_from?(host)
      Check.new(Level::Warn, "target os", "#{profile.target}, but this host is #{host}")
    end

    private def profile_checks(profile : Profile) : Array(Check)
      checks = [] of Check
      checks << target_check(profile)

      seen = Set(String).new
      profile.steps.each do |step|
        step.required_commands.each do |command|
          next unless seen.add?(command)
          checks << required_command_check(profile, command)
        end

        step.delegated_configs.each { |config| checks << delegated_check(step, config) }

        step.required_executable.try { |path| checks << executable_check(path) }
      end

      checks
    end

    private def command_check(command : String, required : Bool = true) : Check
      return Check.new(Level::Pass, "#{command} command", command) if Host.command_exists?(command)
      Check.new(required ? Level::Fail : Level::Warn, "#{command} command", "not found on PATH")
    end

    # A command a step needs. Missing is a failure — unless a step of the
    # profile itself brings it, which is the ordinary shape of a bootstrap:
    # `flatpak` from pacman in one phase and Flatpak apps in the next, an
    # `aur-helper` step ahead of the AUR packages. Failing on that made
    # `doctor` reject the very machine it is run on first, the fresh one.
    private def required_command_check(profile : Profile, command : String) : Check
      check = command_check(command)
      return check unless check.level.fail?

      provider = profile.steps.find(&.provided_commands.includes?(command))
      return check.copy_with(hint: "Install #{command}, or add it to a package step that runs first.") unless provider

      Check.warn("#{command} command", "not installed yet; step '#{provider.name}' installs it")
    end

    # Deliberately does not require a regular file: the executor rejects that
    # case at run time, and `doctor` reports the one thing the user can fix.
    private def executable_check(path : String) : Check
      info = File.info?(path)
      return Check.new(Level::Pass, "shell path", path) if info && info.permissions.owner_execute?
      Check.new(Level::Fail, "shell path", "#{path} is not executable")
    end
  end

  # `fluxion lint` — profile quality and safety advice.
  #
  # Deliberately separate from `validate`: validation answers "would this run",
  # which is a yes/no with an exit code. Lint answers "is this a good profile",
  # which is advice and never fails the command.
  class LintCommand < Command
    def name : String
      "lint"
    end

    def summary : String
      "Score profile quality and flag safety concerns"
    end

    def usage : String
      "fluxion lint [-c FILE] [--format text|json]"
    end

    # The only piece of binstaller's schema Fluxion knows, and it is used to
    # decide whether to say anything at all rather than to validate.
    BINSTALLER_API_VERSION = "binstaller.io/v1alpha1"

    # A profile is a hand-written manifest; anything larger is not one, and
    # `lint` should not read an arbitrary file from the profile's directory
    # without a ceiling.
    MAX_DELEGATED_CONFIG_BYTES = 4_i64 * 1024 * 1024

    record Finding, severity : Diagnostic::Severity, rule : String, step : String, message : String

    @format = Format::Text

    def register(parser : OptionParser) : Nil
      format_option(parser, [Format::Text, Format::Json]) { |value| @format = value }
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      profile = load_profile
      findings = analyse(profile)

      case @format
      when .json? then render_json(profile, findings)
      else             render_text(profile, findings)
      end

      ExitCode::Success
    end

    # Fluxion used to refuse a binary download with no digest at parse time.
    # That refusal now lives in binstaller's own `spec.policy.mode: strict`, so
    # this says when a referenced profile is not asking for it.
    #
    # Best-effort and advisory by design: the file belongs to another tool, may
    # not exist yet when `lint` runs, and its schema is not Fluxion's to
    # validate. Anything unreadable or unrecognised is simply not reported.
    private def binstaller_findings(step : BinstallerProfileStep) : Array(Finding)
      findings = [] of Finding

      info = File.info?(step.config)
      return findings unless info && info.file? && info.size <= MAX_DELEGATED_CONFIG_BYTES

      body = File.read(step.config)
      # The same walker the profile loader uses. A missing key yields a node
      # rather than nil, so reaching `spec.policy.mode` in a file that has
      # neither is a lookup rather than a chain of nil checks.
      root = Config::Node.root(YAML.parse(body))
      return findings unless root["apiVersion"].string? == BINSTALLER_API_VERSION

      spec = root["spec"]
      unless spec["policy"]["mode"].string? == "strict"
        findings << Finding.new(Diagnostic::Severity::Warning, "binstaller-not-strict", step.name,
          "#{File.basename(step.config)} does not set spec.policy.mode: strict, " \
          "so missing checksums and mutable URLs are only flagged rather than refused")
      end

      unpinned = spec["plan"].items.compact_map do |entry|
        # A plan of bare tool names is an ordinary shape for this file, and
        # those entries have no checksum to look for.
        next unless entry.mapping?
        # A declared-but-empty `checksum:` counts as declared: the file is
        # another tool's to interpret, and lint only reports the absent key.
        next unless entry["spec"]["download"]["checksum"].missing?
        entry["name"].string?
      end

      unless unpinned.empty?
        findings << Finding.new(Diagnostic::Severity::Warning, "binstaller-unpinned", step.name,
          "#{unpinned.size == 1 ? "1 entry declares" : "#{unpinned.size} entries declare"} " \
          "no checksum: #{unpinned.first(5).join(", ")}")
      end

      findings
    rescue
      # Advisory by contract. The file belongs to another tool and is written
      # by hand, so it can be anything up to and including text `YAML.parse`
      # refuses, which turned `lint` into a crash with a contextless message
      # naming neither the file nor the step. The shapes that used to raise
      # further down — an empty placeholder, a plan of bare tool names — are
      # ordinary states for it to be in, and the walk above absorbs them.
      [] of Finding
    end

    private def analyse(profile : Profile) : Array(Finding)
      findings = [] of Finding

      profile.steps.each do |step|
        case step
        when ShellCommandStep
          findings.concat(command_findings(step))
        when ShellScriptStep
          findings.concat(script_findings(step))
          step.scripts.each do |script|
            next unless script.remote?
            findings << Finding.new(Diagnostic::Severity::Info, "remote-script", step.name,
              "runs a remote script; the pinned digest is what makes this reviewable")
          end
        when ManualStep
          next if step.probe_command
          findings << Finding.new(Diagnostic::Severity::Warning, "manual-without-probe", step.name,
            "has no probeCommand, so it can never be marked complete and will block every rerun")
        when BinstallerProfileStep
          findings.concat(binstaller_findings(step))
        end

        # Advice, not a warning. Such a step used to run on every apply; it
        # now runs once and is skipped on the record of that run, which is
        # what most one-off commands want. What a probe adds is that the host
        # is asked — worth knowing, and not worth ten points of the score.
        if step.mutating? && step.probe_command.nil? && unprobeable?(step)
          findings << Finding.new(Diagnostic::Severity::Info, "no-probe", step.name,
            "#{step.kind} has no probeCommand, so it runs once and is then trusted from state; " \
            "add one to have the host asked instead")
        end
      end

      findings
    end

    # Kinds Fluxion cannot check on its own. Everything else has a typed probe.
    private def unprobeable?(step : Step) : Bool
      step.is_a?(ShellCommandStep) || step.is_a?(ShellScriptStep) || step.is_a?(ToolchainStep)
    end

    DESTRUCTIVE   = /\brm\s+-[a-z]*[rf]|\bmkfs\b|\bdd\s+if=|>\s*\/dev\/[sn]d/
    PIPE_TO_SHELL = /\b(curl|wget)\b[^|]*\|\s*(sudo\s+)?(ba|z|)sh\b/
    EMBEDDED_SUDO = /(^|\s)sudo\s/

    private def command_findings(step : ShellCommandStep) : Array(Finding)
      shell_text_findings(step.name, step.commands.compact_map(&.shell_command))
    end

    # An inline `content:` body is shell text handed straight to an
    # interpreter, so it earns the same reading as a `commands` entry. It used
    # to be invisible here: a body could pipe curl into sh and lint said
    # nothing, while the identical text in a `commands` step was flagged.
    private def script_findings(step : ShellScriptStep) : Array(Finding)
      shell_text_findings(step.name, step.scripts.compact_map(&.content))
    end

    private def shell_text_findings(name : String, texts : Array(String)) : Array(Finding)
      findings = [] of Finding

      texts.each do |text|
        if text.matches?(PIPE_TO_SHELL)
          # The whole point of the typed kinds is that a remote script gets
          # pinned and verified; a pipe to a shell opts out of all of it.
          findings << Finding.new(Diagnostic::Severity::Warning, "pipe-to-shell", name,
            "pipes downloaded content into a shell; use a shell-script step with a sha256 instead")
        end

        if text.matches?(DESTRUCTIVE)
          findings << Finding.new(Diagnostic::Severity::Warning, "destructive-command", name,
            "looks destructive; consider a confirm guard so it needs --yes")
        end

        if text.matches?(EMBEDDED_SUDO)
          findings << Finding.new(Diagnostic::Severity::Info, "embedded-sudo", name,
            "embeds sudo; set sudo: true so Fluxion can authenticate once up front")
        end
      end

      findings
    end

    # A single number is what makes a profile's quality comparable over time.
    # Errors would already have failed validation, so only advice is weighed.
    private def score(findings : Array(Finding)) : Int32
      penalty = findings.sum do |finding|
        finding.severity.warning? ? 10 : 3
      end
      Math.max(0, 100 - penalty)
    end

    private def render_text(profile : Profile, findings : Array(Finding)) : Nil
      value = score(findings)
      styled_score = case value
                     when .>=(90) then Style.green(value.to_s)
                     when .>=(70) then Style.yellow(value.to_s)
                     else              Style.red(value.to_s)
                     end

      puts "Profile: #{Style.bold(profile.name)}"
      puts "Quality score: #{styled_score}#{Style.dim("/100")}"

      if findings.empty?
        puts
        puts "#{Style.green(Symbols.success)} No lint findings."
        return
      end

      puts
      width = findings.max_of(&.rule.size)
      findings.each do |finding|
        label = finding.severity.warning? ? Style.yellow("warning") : Style.blue("info")
        puts "#{label} #{Style.pad(finding.rule, width)}  #{Style.cyan(finding.step)}: #{finding.message}"
      end
    end

    private def render_json(profile : Profile, findings : Array(Finding)) : Nil
      puts({
        "profileName" => profile.name,
        "score"       => score(findings),
        "findings"    => findings.map do |finding|
          {
            "severity" => finding.severity.label,
            "rule"     => finding.rule,
            "step"     => finding.step,
            "message"  => finding.message,
          }
        end,
      }.to_json)
    end
  end
end
