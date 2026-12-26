require "../spec_helper"

# `Interpolator` rewrites every string in a profile before anything is mapped,
# and it owns a security rule — no substitution into a shell expression — that
# had no coverage at all.
private def interpolate(yaml : String, host : Fluxion::HostFacts = Fluxion::HostFacts.new)
  subject = Fluxion::Config::Interpolator.new(host)
  result = subject.interpolate(Fluxion::Config::Node.root(YAML.parse(yaml)))
  {result, subject.diagnostics}
end

# Environment variables are a real input to this class, so the specs that depend
# on one set it for their own duration rather than assuming the runner's.
private def with_env(name : String, value : String, &)
  previous = ENV[name]?
  ENV[name] = value
  begin
    yield
  ensure
    previous ? (ENV[name] = previous) : ENV.delete(name)
  end
end

describe Fluxion::Config::Interpolator do
  describe "what counts as a token" do
    it "substitutes a braced variable" do
      with_env("FLUXION_SPEC_TOKEN", "resolved") do
        result, diagnostics = interpolate("value: pre-${FLUXION_SPEC_TOKEN}-post")

        diagnostics.empty?.should be_true
        result["value"].as_s.should eq("pre-resolved-post")
      end
    end

    it "leaves shell syntax alone" do
      # `$(...)`, backticks and bare `$VAR` belong to whatever shell eventually
      # reads them, so interpreting them here would change their meaning.
      result, diagnostics = interpolate(<<-YAML)
        a: $(date)
        b: "`hostname`"
        c: $HOME
        d: "*.txt"
        YAML

      diagnostics.empty?.should be_true
      result["a"].as_s.should eq("$(date)")
      result["b"].as_s.should eq("`hostname`")
      result["c"].as_s.should eq("$HOME")
      result["d"].as_s.should eq("*.txt")
    end

    it "never interpolates a mapping key" do
      # A variable naming a schema field would make the document's shape depend
      # on the environment.
      with_env("FLUXION_SPEC_KEY", "surprise") do
        result, _ = interpolate("${FLUXION_SPEC_KEY}: value")

        result.as_h.keys.map(&.as_s).should eq(["${FLUXION_SPEC_KEY}"])
      end
    end

    it "reports an unresolved variable rather than leaving it silently" do
      result, diagnostics = interpolate("value: ${FLUXION_SPEC_DEFINITELY_UNSET}")

      diagnostics.empty?.should be_false
      result["value"].as_s.should eq("${FLUXION_SPEC_DEFINITELY_UNSET}")
    end

    it "reports an empty token" do
      _, diagnostics = interpolate("value: ${}")

      diagnostics.empty?.should be_false
    end
  end

  describe "spec.vars" do
    it "resolves vars against each other" do
      result, diagnostics = interpolate(<<-YAML)
        spec:
          vars:
            base: /opt
            full: ${base}/tools
          value: ${full}/bin
        YAML

      diagnostics.empty?.should be_true
      result["spec"]["value"].as_s.should eq("/opt/tools/bin")
    end

    it "reports a cyclic reference instead of looping" do
      _, diagnostics = interpolate(<<-YAML)
        spec:
          vars:
            a: ${b}
            b: ${a}
        YAML

      diagnostics.empty?.should be_false
    end

    it "lets spec.vars win over the environment, directly and through another var" do
      # A profile's own declaration means the same thing in a terminal, over
      # SSH and in a container. The environment used to win for a direct
      # reference and lose for a nested one.
      with_env("FLUXION_SPEC_PRECEDENCE", "from-env") do
        result, _ = interpolate(<<-YAML)
          spec:
            vars:
              FLUXION_SPEC_PRECEDENCE: from-profile
              nested: "${FLUXION_SPEC_PRECEDENCE}!"
            value: ${FLUXION_SPEC_PRECEDENCE}
            nested: ${nested}
            explicit: ${env.FLUXION_SPEC_PRECEDENCE}
          YAML

        result["spec"]["value"].as_s.should eq("from-profile")
        result["spec"]["nested"].as_s.should eq("from-profile!")
        result["spec"]["explicit"].as_s.should eq("from-env")
      end
    end
  end

  describe "host facts" do
    it "exposes the detected host" do
      host = Fluxion::HostFacts.new(Fluxion::Distribution::Fedora, Fluxion::OsFamily::Fedora,
        "fedora", "41", nil, Fluxion::Architecture::Amd64)
      result, diagnostics = interpolate("value: ${host.os.name}-${host.os.arch}", host)

      diagnostics.empty?.should be_true
      result["value"].as_s.should eq("fedora-amd64")
    end
  end

  describe "escaping" do
    it "renders $${name} as a literal ${name} without looking it up" do
      result, diagnostics = interpolate(<<-YAML)
        line: export PATH="$${HOME}/bin:$${PATH}"
        tail: ${HOME}
        bash: $${XDG_CONFIG_HOME:-$HOME/.config}
        YAML

      diagnostics.empty?.should be_true
      result["line"].as_s.should eq(%(export PATH="${HOME}/bin:${PATH}"))
      result["tail"].as_s.should eq(Fluxion::Host.home)
      result["bash"].as_s.should eq("${XDG_CONFIG_HOME:-$HOME/.config}")
    end

    it "names the escape when a token cannot be resolved" do
      _, diagnostics = interpolate("value: ${FLUXION_SPEC_NO_SUCH_VARIABLE}")

      diagnostics.errors.first.to_s.should contain("references unresolved variable ${FLUXION_SPEC_NO_SUCH_VARIABLE}")
      diagnostics.errors.first.to_s.should contain("$${...}")
    end

    it "suggests the variable a misspelt name is closest to" do
      _, diagnostics = interpolate(<<-YAML)
        spec:
          vars:
            binDir: /opt/bin
          value: ${bindir}
        YAML

      diagnostics.errors.first.to_s.should contain("did you mean ${binDir}?")
    end
  end

  describe "built-in variables" do
    it "exposes the profile directory and name" do
      subject = Fluxion::Config::Interpolator.new(Fluxion::HostFacts.new, base_dir: "/srv/dotfiles")
      result = subject.interpolate(Fluxion::Config::Node.root(YAML.parse(<<-YAML)))
        metadata:
          name: laptop
        value: ${profile.dir}/files/${profile.name}.conf
        YAML

      subject.diagnostics.empty?.should be_true
      result["value"].as_s.should eq("/srv/dotfiles/files/laptop.conf")
    end

    it "resolves ${USER} from the account when USER and LOGNAME are unset" do
      # Unset under `docker exec`, systemd and cron. An empty string here used
      # to reach argv as an empty argument.
      saved = {"USER" => ENV["USER"]?, "LOGNAME" => ENV["LOGNAME"]?}
      ENV.delete("USER")
      ENV.delete("LOGNAME")
      begin
        result, diagnostics = interpolate("value: ${USER}")
        unless diagnostics.empty?
          # An account with no passwd entry has no name to offer; that must
          # be a diagnostic, never an empty string.
          diagnostics.errors.first.to_s.should contain("unresolved variable ${USER}")
          next
        end
        result["value"].as_s.should_not be_empty
      ensure
        saved.each { |name, value| value ? (ENV[name] = value) : ENV.delete(name) }
      end
    end

    it "exposes the host's own ID beside the distribution it maps to" do
      host = Fluxion::HostFacts.new(Fluxion::Distribution::Arch, Fluxion::OsFamily::Arch, "cachyos",
        hostname: "thinkpad")
      result, _ = interpolate("value: ${host.os.id}/${host.os.distribution}/${host.hostname}", host)

      result["value"].as_s.should eq("cachyos/arch/thinkpad")
    end
  end

  describe "shell expressions" do
    it "never substitutes into a command step's commands" do
      # The whole point: substituting into a field a shell will parse cannot be
      # made safe without reimplementing every shell grammar. The token is
      # left for the shell, which expands it as data rather than as syntax.
      with_env("FLUXION_SPEC_INJECT", "; rm -rf /") do
        result, diagnostics = interpolate(<<-YAML)
          spec:
            phases:
              - name: base
                steps:
                  - name: risky
                    kind: commands
                    spec:
                      commands:
                        - echo ${FLUXION_SPEC_INJECT}
          YAML

        diagnostics.empty?.should be_true
        command = result["spec"]["phases"][0]["steps"][0]["spec"]["commands"][0]
        command.as_s.should eq("echo ${FLUXION_SPEC_INJECT}")
      end
    end

    it "leaves $${...} in a shell expression exactly as written" do
      # The docs promise the shell gets the text as it stands. `$${x}` lost a
      # dollar on the way, which is a different script.
      result, diagnostics = interpolate(<<-YAML)
        spec:
          vars:
            editor: vim
          phases:
            - name: base
              steps:
                - name: literal
                  kind: shell-scripts
                  spec:
                    scripts:
                      - shell: bash
                        content: printf '%s' '$${x}' "$${editor}"
                        args: ["$${x}"]
        YAML

      diagnostics.empty?.should be_true
      script = result["spec"]["phases"][0]["steps"][0]["spec"]["scripts"][0]
      script["content"].as_s.should eq(%(printf '%s' '$${x}' "$${editor}"))
      # An argument is not shell text: there the escape still means a literal.
      script["args"][0].as_s.should eq("${x}")
    end

    it "refuses a profile variable in unless and probeCommand" do
      %w[unless probeCommand].each do |field|
        with_env("FLUXION_SPEC_INJECT", "x") do
          _, diagnostics = interpolate(<<-YAML)
            spec:
              vars:
                FLUXION_SPEC_INJECT: y
              phases:
                - name: base
                  steps:
                    - name: risky
                      kind: commands
                      #{field}: test -f ${FLUXION_SPEC_INJECT}
                      spec: {}
            YAML

          diagnostics.empty?.should be_false
        end
      end
    end

    it "refuses a profile variable in an assert step's command" do
      with_env("FLUXION_SPEC_INJECT", "x") do
        _, diagnostics = interpolate(<<-YAML)
          spec:
            vars:
              FLUXION_SPEC_INJECT: y
            phases:
              - name: base
                steps:
                  - name: check
                    kind: assert
                    spec:
                      command: test -f ${FLUXION_SPEC_INJECT}
          YAML

        diagnostics.empty?.should be_false
      end
    end

    it "still substitutes into ordinary fields of the same step" do
      # The rule is scoped to shell-parsed fields, not to the whole step.
      with_env("FLUXION_SPEC_SAFE", "tools") do
        result, diagnostics = interpolate(<<-YAML)
          spec:
            phases:
              - name: base
                steps:
                  - name: pkgs
                    kind: dnf-packages
                    description: install ${FLUXION_SPEC_SAFE}
                    spec:
                      packages: [git]
          YAML

        diagnostics.empty?.should be_true
        result["spec"]["phases"][0]["steps"][0]["description"].as_s.should eq("install tools")
      end
    end
  end
end
