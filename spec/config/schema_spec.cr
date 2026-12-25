require "../spec_helper"

private def errors(body : String, host : Fluxion::HostFacts = ProfileHelpers.fedora_host) : Array(String)
  ProfileHelpers.parse(ProfileHelpers.manifest(body), host).error_messages
end

describe Fluxion::Config::Schema do
  it "declares the spec fields of every step kind" do
    # A kind with no entry would have its spec go unchecked, which is the
    # hole this table exists to close.
    Fluxion::Config::Schema::STEP_SPECS.keys.sort!.should eq(Fluxion::Config::PlanKinds.ids.sort!)
  end

  it "points every alias at a field that exists" do
    tables = Fluxion::Config::Schema::STEP_SPECS.values +
             [Fluxion::Config::Schema::PROFILE, Fluxion::Config::Schema::WHEN, Fluxion::Config::Schema::PHASE]
    tables.each do |fields|
      fields.aliases.each { |_, canonical| fields.fields.has_key?(canonical).should be_true }
    end
  end

  it "accepts every source section the manifest parses" do
    Fluxion::Config::Schema::SOURCES.keys.sort!.should eq(Fluxion::Config::Manifest::SOURCE_SECTIONS.keys.sort!)
  end

  describe "suggestions" do
    fields = Fluxion::Config::Schema::PHASE

    it "suggests the field a case slip or a typo was meant to be" do
      fields.suggestion_for("dependson").should eq("dependsOn")
      fields.suggestion_for("dependOn").should eq("dependsOn")
      fields.suggestion_for("wen").should eq("when")
    end

    it "expands an abbreviation" do
      Fluxion::Config::Schema::WHEN.suggestion_for("distro").should eq("distribution")
    end

    it "suggests nothing for a word that resembles no field" do
      fields.suggestion_for("colour").should be_nil
    end
  end
end

describe Fluxion::Config::FieldCheck do
  it "rejects an unknown key at the top level, in metadata and in spec" do
    yaml = ProfileHelpers.manifest("- name: a\n  kind: manual\n  spec:\n    message: hi\n    probeCommand: 'true'")
      .sub("metadata:", "extra: 1\nmetadata:\n  lables: {}")
      .sub("  target:", "  polcy: {}\n  target:")
    messages = ProfileHelpers.parse(yaml).error_messages

    messages.should contain("error extra: unknown field 'extra' (accepted here: apiVersion, kind, metadata, spec)")
    messages.should contain("error metadata.lables: unknown field 'lables' (did you mean 'labels'?)")
    messages.should contain("error spec.polcy: unknown field 'polcy' (did you mean 'policy'?)")
  end

  it "rejects an unknown key on a phase, a step, a spec and a nested item" do
    yaml = ProfileHelpers.manifest_phases(<<-PHASES)
      - name: base
        dependson: [core]
        steps:
          - name: tools
            kind: dnf-packages
            wen: {distribution: fedora}
            spec:
              pakages: [git]
              packages:
                - name: git
                  verison: "1"
      PHASES
    messages = ProfileHelpers.parse(yaml, ProfileHelpers.fedora_host).error_messages

    messages.should contain("error spec.phases[0].dependson: unknown field 'dependson' (did you mean 'dependsOn'?)")
    messages.should contain("error spec.phases[0].steps[0].wen: unknown field 'wen' (did you mean 'when'?)")
    messages.should contain("error spec.phases[0].steps[0].spec.pakages: unknown field 'pakages' (did you mean 'packages'?)")
    messages.should contain("error spec.phases[0].steps[0].spec.packages[0].verison: unknown field 'verison' (accepted here: name)")
  end

  it "accepts every documented alias" do
    errors(<<-STEPS).should be_empty
      - name: apps
        kind: flatpak-packages
        spec:
          appIds: [org.example.App]
      - name: shell
        kind: default-shell
        spec:
          shellPath: /usr/bin/zsh
      - name: files
        kind: file-writes
        spec:
          writes:
            - destination: /tmp/x
              content: x
      - name: run
        kind: commands
        spec:
          commands:
            - name: one
              run: "true"
              cwd: /tmp
      STEPS
  end

  it "rejects a boolean that is not one instead of using the default" do
    # `sudo: ture` used to run the command unprivileged without a word.
    errors(<<-STEPS).should contain("error spec.phases[0].steps[0].spec.commands[0].sudo: must be true or false (got 'ture')")
      - name: run
        kind: commands
        spec:
          commands:
            - name: one
              run: "true"
              sudo: ture
      STEPS
  end

  it "rejects an integer that is not one, including one too large to hold" do
    messages = errors(<<-STEPS)
      - name: run
        kind: commands
        spec:
          commands:
            - name: one
              run: "true"
              timeoutSeconds: abc
            - name: two
              run: "true"
              timeoutSeconds: 99999999999
      STEPS

    messages.should contain("error spec.phases[0].steps[0].spec.commands[0].timeoutSeconds: must be a whole number (got 'abc')")
    messages.should contain("error spec.phases[0].steps[0].spec.commands[1].timeoutSeconds: must be a whole number (got '99999999999')")
  end

  it "rejects a list or map member that is not a scalar instead of dropping it" do
    messages = errors(<<-STEPS)
      - name: git
        kind: git-config
        spec:
          entries:
            user.name: [a, b]
      - name: pause
        kind: interrupt
        spec:
          instructions:
            - fine
            - {not: fine}
      STEPS

    messages.should contain("error spec.phases[0].steps[0].spec.entries.['user.name']: must be a string (got a list)")
    messages.should contain("error spec.phases[0].steps[1].spec.instructions[1]: must be a string (got an object)")
  end

  it "reads an unquoted version as the text that was written" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS))
      - name: tools
        kind: tool-packages
        spec:
          backend: npm-global
          packages:
            - name: typescript
              version: 5.10
      STEPS

    result.error_messages.should be_empty
    result.step("tools").as(Fluxion::ToolPackagesStep).packages.first.version.should eq("5.10")
  end

  it "reads an unquoted file mode as the mode that was written" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS))
      - name: files
        kind: file-writes
        spec:
          files:
            - destination: /etc/x.conf
              content: x
              mode: 0644
            - destination: /etc/y.conf
              content: y
              mode: 0600
      STEPS

    result.error_messages.should be_empty
    result.step("files").as(Fluxion::FileWriteStep).files.map(&.mode).should eq(["0644", "0600"])
  end

  it "reads a key that YAML 1.1 calls a boolean as the name it is" do
    yaml = ProfileHelpers.manifest("- name: a\n  kind: manual\n  spec:\n    message: hi\n    probeCommand: 'true'\n    on: x")
    ProfileHelpers.parse(yaml).error_messages.join.should contain("spec.phases[0].steps[0].spec.on: unknown field 'on'")
  end

  it "keeps a step called off, and an environment variable called ON or NO" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS))
      - name: off
        kind: commands
        spec:
          commands:
            - run: "true"
              env: {ON: 1, NO: 0, YES: y}
      STEPS

    result.error_messages.should be_empty
    item = result.step("off").as(Fluxion::ShellCommandStep).commands.first
    item.environment.map { |variable| {variable.name, variable.value} }.should eq([{"ON", "1"}, {"NO", "0"}, {"YES", "y"}])
  end

  it "reports a key that is not a name in a mapping of free keys" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS))
      - name: a
        kind: commands
        spec:
          commands:
            - run: "true"
              env:
                ? [A, B]
                : x
      STEPS

    result.error_messages.join.should contain("env: has a key that is not a string")
  end

  it "still reads a flag written as a YAML 1.1 word" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS))
      - name: a
        kind: commands
        spec:
          commands:
            - {run: "true", sudo: yes}
            - {run: "false", sudo: off}
            - {run: "id", sudo: y}
      STEPS

    result.error_messages.should be_empty
    result.step("a").as(Fluxion::ShellCommandStep).commands.map(&.sudo?).should eq([true, false, true])
  end
end
