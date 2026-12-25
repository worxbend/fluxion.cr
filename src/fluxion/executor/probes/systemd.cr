module Fluxion::Executor
  # systemd units, checked against the state the profile asked for.
  class SystemdUnitProbe < Probe
    # Every word `systemctl is-enabled` and `systemctl is-active` can print.
    #
    # The lists exist because the runner folds stderr into stdout, so a
    # systemctl that cannot answer at all — the ordinary case inside a
    # container, where it writes "System has not been booted with systemd as
    # init system (PID 1). Can't operate." and exits 1 — hands this probe a
    # sentence where a state word belongs. Exit codes cannot tell the two
    # apart, because the legitimate `disabled` also exits 1 and `is-active`
    # exits non-zero for the legitimate `inactive` and `failed`. The word
    # itself is the only signal that a question was answered.
    IS_ENABLED_WORDS = %w[enabled enabled-runtime linked linked-runtime alias
      masked masked-runtime static indirect disabled generated transient
      not-found bad bad-setting]

    IS_ACTIVE_WORDS = %w[active reloading inactive deactivating activating
      failed maintenance refreshing unknown]

    def supports?(item : StepItem) : Bool
      item.item_type.systemd_unit?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      return InstallationStatus::Unknown.new(item.key, "systemctl is not available") unless runner.command_exists?("systemctl")

      step = item.step.as?(SystemdUnitStep)
      unit = step.try(&.units.find { |candidate| candidate.qualified_name == item.key })
      scope = step.try(&.scope) || SystemdScope::System

      # `is-enabled` reads unit files and symlinks, so it answers with or
      # without a running manager.
      enabled = runner.run(systemctl(scope, "is-enabled", item.key))
      word = enabled.stdout.lines.first?.try(&.strip) || ""
      unless IS_ENABLED_WORDS.includes?(word)
        # The rejected text, not the exit code, is why this probe gave up —
        # `disabled` exits 1 legitimately, so the code says nothing on its own.
        # The runner merges stderr into stdout, so the text quoted here is the
        # diagnostic systemctl actually produced.
        return InstallationStatus::Unknown.new(item.key,
          "systemctl is-enabled said #{word.inspect} (exit #{enabled.exit_code})")
      end

      return InstallationStatus::InstalledByProbe.new(item.key, word) if unit.nil?

      if complaint = boot_drift(unit, word)
        return InstallationStatus::NotInstalled.new(item.key, "drifted: #{complaint}")
      end
      return InstallationStatus::InstalledByProbe.new(item.key, word) if unit.state.unchanged?

      # Whether a unit is running is a question for a manager. Where there is
      # none — a container, an image build — nothing can start it and nothing
      # can say, and the unit is as converged as that host allows: it is set
      # up to do the right thing at the next real boot.
      return InstallationStatus::InstalledByProbe.new(item.key, word) unless SystemdManager.running?(scope)

      runtime_status(item, unit, scope, word, runner)
    end

    # What is wrong with how the unit is set up for boot, or nil.
    private def boot_drift(unit : SystemdUnit, word : String) : String?
      masked = word.starts_with?("masked")
      return masked ? nil : "#{word}, want masked" if unit.masked?

      if masked
        return "masked, want enabled" if unit.enabled?
        # Masked is disabled and then some, so only an explicit
        # `masked: false` makes it something to undo.
        return unit.unmask? ? "masked, want unmasked" : nil
      end

      enabled = SystemdUnit::ALREADY_ENABLED.includes?(word)
      return enabled ? "#{word}, want disabled" : nil unless unit.enabled?
      # Units with no [Install] section cannot be enabled and are reachable
      # as a dependency, so requiring `enabled` of them would never pass.
      return if enabled || SystemdUnit::NOT_ENABLEABLE.includes?(word)
      "#{word}, want enabled"
    end

    private def runtime_status(item : StepItem, unit : SystemdUnit, scope : SystemdScope, word : String,
                               runner : ShellRunner) : InstallationStatus
      active = runner.run(systemctl(scope, "is-active", item.key))
      state = active.stdout.lines.first?.try(&.strip) || ""
      unless IS_ACTIVE_WORDS.includes?(state)
        return InstallationStatus::Unknown.new(item.key,
          "systemctl is-active said #{state.inspect} (exit #{active.exit_code})")
      end

      # `unknown` is in the vocabulary above even though systemd does not list
      # it among the active states, because `is-active` prints it for a unit it
      # has never heard of; treating that as "not running" is the honest
      # reading, and it is what this probe did before the allowlist existed.
      running = state == "active"

      return InstallationStatus::InstalledByProbe.new(item.key, word) if unit.state.started? == running
      InstallationStatus::NotInstalled.new(item.key, "drifted: #{state}, want #{unit.state}")
    end

    private def systemctl(scope : SystemdScope, verb : String, unit : String) : Command
      environment = scope.user? ? SystemdManager.user_environment : {} of String => String
      Command.new(["systemctl", verb, unit, scope.flag], env: environment, timeout: PROBE_TIMEOUT)
    end
  end
end
