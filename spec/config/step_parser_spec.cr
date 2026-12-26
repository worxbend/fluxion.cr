require "../spec_helper"

private SHA = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

# Every step reaches the parser through its kind, which is the only entry point
# there is. These specs stay at the field level: what the kind resolves to is
# the manifest spec's business, what each `spec:` payload accepts is this one's.
private def parse_step(yaml : String, distribution : String = "fedora")
  ProfileHelpers.parse(ProfileHelpers.manifest(yaml, distribution))
end

describe Fluxion::Config::StepParser do
  # `binary-downloads` was removed: binstaller owns download, verification and
  # install now. Its trust tests went with it — the guarantees live in the
  # binstaller profile's `spec.policy.mode: strict`.
  describe "retired kinds" do
    it "names what took over rather than guessing at a typo" do
      result = parse_step(<<-STEP)
        - name: kubectl
          kind: binary-downloads
          spec:
            binaryName: kubectl
        STEP

      message = result.error_messages.find!(&.includes?("was removed"))
      message.should contain("binstaller-profile")
    end
  end

  describe "repository kinds" do
    it "requires a key URL and its checksum together" do
      result = parse_step(<<-STEP)
        - name: docker
          kind: rpm-repository
          spec:
            baseUrl: https://download.docker.com/linux/fedora/stable
            gpgKeyUrl: https://download.docker.com/linux/fedora/gpg
        STEP

      message = result.error_messages.find!(&.includes?("configured together"))
      message.should contain("the digest is what makes the key trustworthy")
    end

    it "does not also call a rejected key URL missing" do
      # The URL is declared, so "gpgCheck requires a signing-key URL" on top of
      # the scheme complaint would tell the same path first that its value is
      # wrong and then that it is absent.
      result = parse_step(<<-STEP)
        - name: docker
          kind: rpm-repository
          spec:
            baseUrl: https://download.docker.com/linux/fedora/stable
            gpgKeyUrl: http://download.docker.com/linux/fedora/gpg
            checksum:
              algorithm: sha256
              value: #{SHA}
        STEP

      result.error_messages.any?(&.includes?("must use https")).should be_true
      result.error_messages.any?(&.includes?("requires a signing-key URL")).should be_false
    end

    it "still requires a key when neither half of the pair is declared" do
      # An explicitly null `gpgKeyUrl` counts as undeclared, so the trust check
      # has to keep firing for it rather than reading the key as "reported on".
      result = parse_step(<<-STEP)
        - name: docker
          kind: rpm-repository
          spec:
            baseUrl: https://download.docker.com/linux/fedora/stable
            gpgKeyUrl:
            checksum:
        STEP

      result.error_messages.any?(&.includes?("requires a signing-key URL")).should be_true
    end

    it "refuses an enabled repository that disables gpgCheck" do
      result = parse_step(<<-STEP)
        - name: docker
          kind: rpm-repository
          spec:
            baseUrl: https://download.docker.com/linux/fedora/stable
            enabled: true
            gpgCheck: false
        STEP

      result.error_messages.any?(&.includes?("must enforce gpgCheck")).should be_true
    end

    it "confines the repo file to the manager's directory" do
      result = parse_step(<<-STEP)
        - name: docker
          kind: rpm-repository
          spec:
            baseUrl: https://download.docker.com/linux/fedora/stable
            repoFile: /tmp/docker.repo
            gpgCheck: false
            enabled: false
        STEP

      result.error_messages.any?(&.includes?("/etc/yum.repos.d")).should be_true
    end

    it "rejects an APT source option that bypasses verification" do
      result = parse_step(<<-STEP, distribution: "debian")
        - name: docker
          kind: apt-repository
          spec:
            source: "deb [trusted=yes] https://download.docker.com/linux/debian bookworm stable"
        STEP

      result.error_messages.any?(&.includes?("option is not allowed: trusted")).should be_true
    end

    it "rejects an APT source whose signed-by disagrees with the keyring" do
      result = parse_step(<<-STEP, distribution: "debian")
        - name: docker
          kind: apt-repository
          spec:
            source: "deb [arch=amd64 signed-by=/etc/apt/keyrings/other.gpg] https://download.docker.com/linux/debian bookworm stable"
            keyring: /etc/apt/keyrings/docker.gpg
            signingKeyUrl: https://download.docker.com/linux/debian/gpg
            checksum:
              algorithm: sha256
              value: #{SHA}
        STEP

      result.error_messages.any?(&.includes?("signed-by option must match")).should be_true
    end

    it "requires a checksum for a Flatpak descriptor" do
      result = parse_step(<<-STEP)
        - name: flathub
          kind: flatpak-remote
          spec:
            remote: flathub
            url: https://flathub.org/repo/flathub.flatpakrepo
        STEP

      result.error_messages.any?(&.includes?("required for the Flatpak repository descriptor")).should be_true
    end

    it "refuses an enabled network repository whose packages need no trusted signature" do
      ["Optional TrustAll", "Never", "Required TrustAll", "PackageOptional", "Required PackageNever"].each do |level|
        result = parse_step(<<-STEP, distribution: "arch")
          - name: chaotic-aur
            kind: pacman-repository
            spec:
              server: https://cdn-mirror.chaotic.cx/chaotic-aur/x86_64
              sigLevel: #{level}
          STEP

        result.error_messages.any?(&.includes?("must require signed packages from trusted keys")).should be_true
      end
    end

    it "accepts the SigLevel Arch and CachyOS configure their own repositories with" do
      # It used to demand signed databases, which almost no Arch-family
      # repository publishes, and so rejected the one value that works.
      ["Required DatabaseOptional", "Required DatabaseOptional TrustedOnly",
       "PackageRequired PackageTrustedOnly", "DatabaseNever", "Required DatabaseTrustAll"].each do |level|
        result = parse_step(<<-STEP, distribution: "arch")
          - name: chaotic-aur
            kind: pacman-repository
            spec:
              server: https://cdn-mirror.chaotic.cx/$repo/$arch
              sigLevel: #{level}
          STEP

        result.errors.should be_empty
      end
    end

    it "lets a repository inherit pacman.conf's SigLevel by declaring none" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: chaotic-aur
          kind: pacman-repository
          spec:
            include: /etc/pacman.d/chaotic-mirrorlist
        STEP

      result.errors.should be_empty
      result.step("chaotic-aur").as(Fluxion::PacmanRepositoryStep).sig_level.should be_nil
    end

    it "still rejects a SigLevel token pacman does not have" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: chaotic-aur
          kind: pacman-repository
          spec:
            server: https://cdn-mirror.chaotic.cx/$repo/$arch
            sigLevel: Required Sometimes
        STEP

      result.error_messages.any?(&.includes?("unsupported SigLevel tokens: Sometimes")).should be_true
    end

    it "accepts a local repository, with whatever SigLevel its owner chose" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: custom
          kind: pacman-repository
          spec:
            server: file:///srv/pacman/custom
            sigLevel: Optional TrustAll
        STEP

      result.errors.should be_empty
      result.step("custom").as(Fluxion::PacmanRepositoryStep).server.should eq("file:///srv/pacman/custom")
    end

    it "refuses a server that is neither https nor a local directory" do
      ["http://mirror.example/$repo", "file://relative/path", "file:///srv/with space"].each do |server|
        result = parse_step(<<-STEP, distribution: "arch")
          - name: custom
            kind: pacman-repository
            spec:
              server: "#{server}"
          STEP

        result.errors.should_not be_empty
      end
    end

    it "refuses an enabled repository with nowhere to synchronise from" do
      # A section without servers fails every sync of every repository.
      result = parse_step(<<-STEP, distribution: "arch")
        - name: chaotic-aur
          kind: pacman-repository
          spec:
            sigLevel: Required
        STEP

      result.error_messages.any?(&.includes?("needs a server or an include")).should be_true
    end

    it "lets a disabled repository name nothing but itself" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: chaotic-aur
          kind: pacman-repository
          spec:
            enabled: false
        STEP

      result.errors.should be_empty
    end

    it "refuses to treat pacman.conf's options section as a repository" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: options
          kind: pacman-repository
          spec:
            server: https://mirror.example/$repo
        STEP

      result.error_messages.any?(&.includes?("must not be 'options'")).should be_true
    end

    it "refuses a pacman repository in a profile that targets another distribution" do
      result = parse_step(<<-STEP, distribution: "fedora")
        - name: chaotic-aur
          kind: pacman-repository
          spec:
            server: https://cdn-mirror.chaotic.cx/$repo/$arch
        STEP

      result.errors.should_not be_empty
    end

    it "reads a signing key by fingerprint, from a keyserver or a file" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: chaotic-aur
          kind: pacman-repository
          spec:
            server: https://cdn-mirror.chaotic.cx/$repo/$arch
            signingKey:
              fingerprint: 3056 5138 87B7 8AEB 4E3D  6B2F 3056 5138 87B7 8AEB
              keyserver: keyserver.ubuntu.com
        - name: custom
          kind: pacman-repository
          spec:
            server: file:///srv/pacman/custom
            signingKey:
              fingerprint: 3056513887B78AEB4E3D6B2F3056513887B78AEB
              url: file:///srv/pacman/custom.asc
        STEP

      result.errors.should be_empty
      key = result.step("chaotic-aur").as(Fluxion::PacmanRepositoryStep).signing_key.not_nil!
      key.fingerprint.value.should eq("3056513887B78AEB4E3D6B2F3056513887B78AEB")
      key.keyserver.should eq("keyserver.ubuntu.com")
      result.step("custom").as(Fluxion::PacmanRepositoryStep).signing_key.not_nil!.url.should eq("file:///srv/pacman/custom.asc")
    end

    it "refuses a signing key without a full fingerprint, or with an unusable source" do
      ["{keyserver: keyserver.ubuntu.com}", "{fingerprint: 87B78AEB}",
       "{fingerprint: 3056513887B78AEB4E3D6B2F3056513887B78AEB, url: 'http://example.com/key.asc'}",
       "{fingerprint: 3056513887B78AEB4E3D6B2F3056513887B78AEB, keyserver: 'keys.example.com --exec x'}",
       "{fingerprint: 3056513887B78AEB4E3D6B2F3056513887B78AEB, keyserver: a.example, url: 'file:///k.asc'}"].each do |key|
        result = parse_step(<<-STEP, distribution: "arch")
          - name: chaotic-aur
            kind: pacman-repository
            spec:
              server: https://cdn-mirror.chaotic.cx/$repo/$arch
              signingKey: #{key}
          STEP

        result.errors.should_not be_empty
      end
    end

    it "accepts Required TrustedOnly" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: chaotic-aur
          kind: pacman-repository
          spec:
            server: https://cdn-mirror.chaotic.cx/chaotic-aur/x86_64
            sigLevel: Required TrustedOnly
        STEP

      result.errors.should be_empty
    end

    it "folds SigLevel the way pacman does, later tokens overriding earlier ones" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: chaotic-aur
          kind: pacman-repository
          spec:
            server: https://cdn-mirror.chaotic.cx/chaotic-aur/x86_64
            sigLevel: Optional TrustAll PackageRequired PackageTrustedOnly
        STEP

      result.errors.should be_empty
    end

    it "requires a full fingerprint for every imported key" do
      result = parse_step(<<-STEP)
        - name: keys
          kind: gpg-key
          spec:
            keys:
              - url: https://packages.microsoft.com/keys/microsoft.asc
                fingerprint: BE1229CF
        STEP

      result.error_messages.any?(&.includes?("fingerprint")).should be_true
    end
  end

  describe "shell kinds" do
    it "requires exactly one of script or url" do
      result = parse_step("- name: setup\n  kind: shell-scripts\n  spec: {}\n")
      result.error_messages.any?(&.includes?("exactly one of script, url or content")).should be_true
    end

    it "requires a digest for a remote script" do
      result = parse_step(<<-STEP)
        - name: setup
          kind: shell-scripts
          spec:
            url: https://example.org/install.sh
        STEP

      message = result.error_messages.find!(&.includes?("required for a remote script"))
      message.should contain("verifies the digest before executing")
    end

    it "refuses a digest on a local script" do
      ProfileHelpers.with_profile("echo hi\n", "setup.sh") do |script|
        result = parse_step(<<-STEP)
          - name: setup
            kind: shell-scripts
            spec:
              script: #{script}
              sha256: #{SHA}
          STEP

        result.error_messages.any?(&.includes?("only valid for a remote URL")).should be_true
      end
    end

    it "keeps a shell string and a direct argv distinct" do
      result = parse_step(<<-STEP)
        - name: git-defaults
          kind: commands
          spec:
            commands:
              - "git config --global init.defaultBranch main"
              - argv: [git, config, --global, pull.rebase, "false"]
        STEP

      result.errors.should be_empty
      commands = result.step("git-defaults").as(Fluxion::ShellCommandStep).commands
      commands[0].direct?.should be_false
      commands[0].command.should eq(["/bin/bash", "-lc", "git config --global init.defaultBranch main"])
      commands[1].direct?.should be_true
      commands[1].command.should eq(["git", "config", "--global", "pull.rebase", "false"])
    end

    it "treats an empty allowedExitCodes list as the default" do
      result = parse_step(<<-STEP)
        - name: c
          kind: commands
          spec:
            commands:
              - run: "true"
                allowedExitCodes: []
        STEP

      result.step("c").as(Fluxion::ShellCommandStep).commands.first.allowed_exit_codes.should eq([0])
    end

    it "infers sensitivity from the environment variable name" do
      result = parse_step(<<-STEP)
        - name: c
          kind: commands
          spec:
            commands:
              - run: "true"
                env:
                  GITHUB_TOKEN: abc
                  EDITOR: vim
        STEP

      env = result.step("c").as(Fluxion::ShellCommandStep).commands.first.environment
      env.find! { |v| v.name == "GITHUB_TOKEN" }.sensitive?.should be_true
      env.find! { |v| v.name == "EDITOR" }.sensitive?.should be_false
    end

    it "reads a shell for shell-reload and defaults to zsh" do
      result = parse_step(<<-STEP)
        - name: reload
          kind: shell-reload
          spec:
            shell: bash
        - name: reload-default
          kind: shell-reload
        STEP

      result.errors.should be_empty
      result.step("reload").as(Fluxion::ShellReloadStep).shell.should eq(Fluxion::ShellKind::Bash)
      result.step("reload-default").as(Fluxion::ShellReloadStep).shell.should eq(Fluxion::ShellKind::Zsh)
    end

    it "requires an absolute path for the login shell" do
      result = parse_step("- name: login\n  kind: default-shell\n  spec:\n    shell: zsh\n")
      result.error_messages.any?(&.includes?("must be absolute")).should be_true
    end

    it "gives an assert step a default message naming it" do
      result = parse_step(<<-STEP)
        - name: has-git
          kind: assert
          spec:
            command: command -v git
        STEP

      result.errors.should be_empty
      result.step("has-git").as(Fluxion::AssertStep).message.should contain("has-git")
    end

    it "warns about a manual step with no probe" do
      result = parse_step("- name: login\n  kind: manual\n  spec:\n    message: 'Run gh auth login'\n")
      result.errors.should be_empty
      result.warnings.any?(&.message.includes?("can never be marked complete")).should be_true
    end
  end

  describe "dotfiles-apply" do
    it "takes one config" do
      result = parse_step("- name: dots\n  kind: dotfiles-apply\n  spec:\n    config: /d/install.conf.yaml\n")

      result.errors.should be_empty
      result.step("dots").as(Fluxion::DotbotStep).configs.should eq(["/d/install.conf.yaml"])
    end

    it "takes a list of configs and keeps their order" do
      result = parse_step(<<-STEP)
        - name: dots
          kind: dotfiles-apply
          spec:
            configs:
              - /d/install.conf.yaml
              - /d/arch/install.conf.yaml
        STEP

      result.errors.should be_empty
      result.step("dots").as(Fluxion::DotbotStep).configs
        .should eq(["/d/install.conf.yaml", "/d/arch/install.conf.yaml"])
    end

    it "refuses config and configs together" do
      # Which of the two comes first is the thing an overlay depends on.
      result = parse_step(<<-STEP)
        - name: dots
          kind: dotfiles-apply
          spec:
            config: /d/install.conf.yaml
            configs: [/d/arch/install.conf.yaml]
        STEP

      result.error_messages.any?(&.includes?("cannot be combined with config")).should be_true
    end

    it "refuses an empty list rather than a step that does nothing" do
      result = parse_step("- name: dots\n  kind: dotfiles-apply\n  spec:\n    configs: []\n")
      result.error_messages.any?(&.includes?("must be a non-empty list of paths")).should be_true
    end

    it "refuses an inline object in the list" do
      result = parse_step("- name: dots\n  kind: dotfiles-apply\n  spec:\n    configs:\n      - link: {a: b}\n")
      result.error_messages.any?(&.includes?("must be a path string")).should be_true
    end
  end

  describe "system kinds" do
    it "reports a file-writes step whose file list is empty" do
      # An empty list used to drop the whole step from the profile without a
      # word, so `validate` reported success while `plan` showed nothing.
      result = parse_step(<<-STEP)
        - name: configs
          kind: file-writes
          spec:
            files: []
        STEP

      message = result.error_messages.find!(&.includes?("must contain at least one file"))
      message.should contain("spec.files")
      result.profile.steps.should be_empty
    end

    it "reports a file-writes step whose file list is not a list" do
      result = parse_step(<<-STEP)
        - name: configs
          kind: file-writes
          spec:
            files:
              destination: /etc/tool.conf
              content: enabled=true
        STEP

      result.error_messages.any?(&.includes?("must contain at least one file")).should be_true
    end

    it "reports a group entry it cannot read instead of dropping it" do
      # A mapping in the list used to vanish, so the plan added the user to
      # fewer groups than the profile declares and `validate` said nothing.
      result = parse_step(<<-STEP)
        - name: g
          kind: user-groups
          spec:
            groups:
              - docker
              - name: wheel
        STEP

      result.error_messages.any?(&.includes?("must be a group name")).should be_true
    end

    it "still reads a bare scalar group list" do
      result = parse_step("- name: g\n  kind: user-groups\n  spec:\n    groups: docker\n")
      result.error_messages.should be_empty
    end

    it "rejects group-removal syntax" do
      result = parse_step("- name: g\n  kind: user-groups\n  spec:\n    groups: ['-docker']\n")
      message = result.error_messages.find!(&.includes?("append-only"))
      message.should contain("gpasswd -d")
    end

    it "rejects a bare git config key" do
      result = parse_step(<<-STEP)
        - name: identity
          kind: git-config
          spec:
            entries:
              email: me@example.test
        STEP

      result.error_messages.any?(&.includes?("section.key")).should be_true
    end

    it "requires an immutable commit for a cloned repo" do
      result = parse_step(<<-STEP)
        - name: plugins
          kind: git-repo
          spec:
            repos:
              - url: https://github.com/tmux-plugins/tpm.git
                dest: ~/.tmux/plugins/tpm
                ref: main
        STEP

      message = result.error_messages.find!(&.includes?("40-hex commit"))
      message.should contain("can move")
    end

    it "rejects a repo URL carrying query data" do
      result = parse_step(<<-STEP)
        - name: plugins
          kind: git-repo
          spec:
            repos:
              - url: https://github.com/a/b.git?token=1
                dest: ~/x
                ref: #{"a" * 40}
        STEP

      result.error_messages.any?(&.includes?("query or fragment")).should be_true
    end

    it "refuses a unit that is both masked and enabled" do
      result = parse_step(<<-STEP)
        - name: services
          kind: systemd-unit
          spec:
            units:
              - name: sshd
                enabled: true
                mask: true
        STEP

      result.error_messages.any?(&.includes?("cannot both mask and enable")).should be_true
    end

    it "appends .service to a bare unit name" do
      result = parse_step(<<-STEP)
        - name: services
          kind: systemd-unit
          spec:
            units:
              - docker
        STEP

      result.step("services").as(Fluxion::SystemdUnitStep).units.first.qualified_name
        .should eq("docker.service")
    end

    it "refuses a system-setting step that sets nothing" do
      result = parse_step("- name: s\n  kind: system-setting\n  spec: {}\n")
      result.error_messages.any?(&.includes?("declares no system setting")).should be_true
    end

    it "orders system-setting items predictably" do
      result = parse_step(<<-STEP)
        - name: s
          kind: system-setting
          spec:
            hostname: workstation
            ntp: true
            locale:
              LC_ALL: C
              LANG: en_US.UTF-8
        STEP

      result.step("s").as(Fluxion::SystemSettingStep).item_keys
        .should eq(["ntp", "hostname", "locale:LANG", "locale:LC_ALL"])
    end

    it "refuses distUpgrade together with refreshOnly" do
      result = parse_step(<<-STEP)
        - name: u
          kind: system-update
          spec:
            packageManager: dnf
            distUpgrade: true
            refreshOnly: true
        STEP

      result.error_messages.any?(&.includes?("cannot be both distUpgrade and refreshOnly")).should be_true
    end

    it "refuses refreshOnly with pacman, where it is how a partial upgrade starts" do
      %w[pacman paru yay].each do |manager|
        result = parse_step(<<-STEP, distribution: "arch")
          - name: u
            kind: system-update
            spec:
              packageManager: #{manager}
              refreshOnly: true
          STEP

        message = result.error_messages.find!(&.includes?("refreshOnly is not available with #{manager}"))
        message.should contain("partial upgrade")
      end
    end

    it "still lets the managers with a safe refresh use refreshOnly" do
      result = parse_step(<<-STEP)
        - name: u
          kind: system-update
          spec:
            packageManager: dnf
            refreshOnly: true
        STEP

      result.errors.should be_empty
    end

    it "reads a timeout on a packages step and leaves it unset otherwise" do
      result = parse_step(<<-STEP, distribution: "arch")
        - name: big
          kind: pacman-packages
          spec:
            timeout: 6h
            packages: [texlive]
        - name: small
          kind: pacman-packages
          spec:
            packages: [tree]
        STEP

      result.errors.should be_empty
      result.step("big").as(Fluxion::PackagesStep).timeout.should eq(6.hours)
      result.step("small").as(Fluxion::PackagesStep).timeout.should be_nil
      result.step("small").as(Fluxion::PackagesStep).install_timeout.should eq(2.hours)
    end

    it "parses an ISO-8601 timeout" do
      result = parse_step(<<-STEP)
        - name: u
          kind: system-update
          spec:
            packageManager: dnf
            timeout: PT2H
        STEP

      result.step("u").as(Fluxion::SystemUpdateStep).timeout.should eq(2.hours)
    end

    it "parses a compact timeout" do
      result = parse_step(<<-STEP)
        - name: u
          kind: system-update
          spec:
            packageManager: dnf
            timeout: 30m
        STEP

      result.step("u").as(Fluxion::SystemUpdateStep).timeout.should eq(30.minutes)
    end
  end

  describe "pinned installers" do
    it "refuses an inline Nerd Fonts config and points at the installer's own" do
      # Fluxion used to accept release/families here and render them into the
      # installer's format at run time, which made it the owner of a schema it
      # does not control. Pinning the font release is now the installer config's
      # job — the guarantee moved with the work.
      result = parse_step(<<-STEP)
        - name: fonts
          kind: nerd-fonts
          spec:
            config:
              release: latest
              families: [JetBrainsMono]
        STEP

      message = result.error_messages.find!(&.includes?("not an inline object"))
      message.should contain("nerd-fonts-installer config")
    end

    it "accepts a path to the installer's config" do
      result = parse_step(<<-STEP)
        - name: fonts
          kind: nerd-fonts
          spec:
            config: ./nerd-fonts.yaml
        STEP

      result.errors.should be_empty
      result.step("fonts").as(Fluxion::NerdFontsStep).config.should end_with("nerd-fonts.yaml")
    end

    it "yields one item for the whole config, not one per family" do
      # The executor ignores the item and runs the whole installer, so a
      # profile naming 42 families used to invoke it 42 times.
      result = parse_step(<<-STEP)
        - name: fonts
          kind: nerd-fonts
          spec:
            config: ./nerd-fonts.yaml
        STEP

      result.step("fonts").items.size.should eq(1)
    end

    it "requires a full commit for oh-my-zsh" do
      result = parse_step(<<-STEP)
        - name: omz
          kind: oh-my-zsh
          spec:
            revision: master
            sha256: #{SHA}
        STEP

      result.error_messages.any?(&.includes?("40-character commit")).should be_true
    end

    it "requires a pinned digest for oh-my-zsh too" do
      # The digest is what makes a pinned revision mean anything: without it
      # the installer at that commit is fetched and run unverified.
      result = parse_step(<<-STEP)
        - name: omz
          kind: oh-my-zsh
          spec:
            revision: #{"a" * 40}
        STEP

      result.error_messages.find!(&.includes?("sha256")).should contain("is required")
    end

    it "does not repeat the sha256 error when the digest is present but malformed" do
      # One complaint per problem: `Context#sha256` has already said the value
      # is not a digest, and adding "is required" on top would read as two
      # separate faults.
      result = parse_step(<<-STEP)
        - name: omz
          kind: oh-my-zsh
          spec:
            revision: #{"a" * 40}
            sha256: "not-a-digest"
        STEP

      result.error_messages.count(&.includes?("sha256")).should eq(1)
    end

    it "requires a pinned digest for a toolchain installer" do
      result = parse_step(<<-STEP)
        - name: rust
          kind: toolchain
          spec:
            kind: rustup
            installScriptUrl: https://sh.rustup.rs
        STEP

      message = result.error_messages.find!(&.includes?("sha256"))
      message.should contain("fail-closed")
    end

    it "rejects an unknown toolchain and lists the accepted ones" do
      result = parse_step("- name: t\n  kind: toolchain\n  spec:\n    kind: fnm\n")
      message = result.error_messages.find!(&.includes?("toolchain kind is required"))
      message.should contain("RUSTUP")
    end

    it "accepts nvm as a toolchain, and sources its script for later steps" do
      result = parse_step(<<-STEP)
        - name: nvm
          kind: toolchain
          spec:
            kind: NVM
            installScriptUrl: https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh
            sha256: #{SHA}
        STEP

      result.errors.should be_empty
      step = result.step("nvm").as(Fluxion::ToolchainStep)
      step.interpreter.should eq(Fluxion::ShellKind::Bash)
      step.creates.should eq(File.join(Fluxion::Host.home, ".nvm", "nvm.sh"))
      step.exports.files.should eq([File.join(Fluxion::Host.home, ".nvm", "nvm.sh")])
    end

    it "reads a toolchain's shell, env, creates, timeout and exports" do
      result = parse_step(<<-STEP)
        - name: go
          kind: toolchain
          spec:
            kind: GENERIC
            installScriptUrl: https://example.test/install-go.sh
            sha256: #{SHA}
            shell: bash
            timeout: 5m
            env:
              GO_VERSION: "1.26.5"
            creates: ~/.go/bin/go
            exports:
              path: ["~/.go/bin"]
              env:
                GOPATH: /home/me/.go-workspace
              source: ["~/.go/env.sh"]
        STEP

      result.errors.should be_empty
      step = result.step("go").as(Fluxion::ToolchainStep)
      home = Fluxion::Host.home
      step.shell.should eq(Fluxion::ShellKind::Bash)
      step.timeout.should eq(5.minutes)
      step.environment.map { |variable| {variable.name, variable.value} }.should eq([{"GO_VERSION", "1.26.5"}])
      step.creates.should eq(File.join(home, ".go", "bin", "go"))
      step.exports.path.should eq([File.join(home, ".go", "bin")])
      step.exports.variables.should eq({"GOPATH" => "/home/me/.go-workspace"})
      step.exports.files.should eq([File.join(home, ".go", "env.sh")])
    end

    it "keeps postInstallEnvSource working as a file to source" do
      result = parse_step(<<-STEP)
        - name: rust
          kind: toolchain
          spec:
            kind: RUSTUP
            installScriptUrl: https://sh.rustup.rs
            sha256: #{SHA}
            postInstallEnvSource: ~/.cargo/env
        STEP

      result.errors.should be_empty
      result.step("rust").as(Fluxion::ToolchainStep).exports.files
        .should eq([File.join(Fluxion::Host.home, ".cargo", "env")])
    end

    it "rejects a relative directory in exports.path" do
      result = parse_step(<<-STEP)
        - name: tools
          kind: commands
          spec:
            commands: ["true"]
            exports:
              path: ["bin"]
        STEP

      result.error_messages.find!(&.includes?("exports.path")).should contain("absolute path")
    end

    it "reads exports on commands and shell-scripts" do
      result = parse_step(<<-STEP)
        - name: tools
          kind: commands
          spec:
            commands: ["true"]
            exports:
              path: ["/opt/tools/bin"]
        - name: scripts
          kind: shell-scripts
          spec:
            scripts:
              - name: s
                shell: sh
                content: "true"
            exports:
              env:
                TOOLS_HOME: /opt/tools
        STEP

      result.errors.should be_empty
      result.step("tools").as(Fluxion::ShellCommandStep).exports.path.should eq(["/opt/tools/bin"])
      result.step("scripts").as(Fluxion::ShellScriptStep).exports.variables.should eq({"TOOLS_HOME" => "/opt/tools"})
    end

    it "reads oh-my-zsh plugins and themes, naming them after their repository" do
      result = parse_step(<<-STEP)
        - name: omz
          kind: oh-my-zsh
          spec:
            revision: #{"a" * 40}
            sha256: #{SHA}
            keepZshrc: false
            customDir: ~/.zsh-custom
            plugins:
              - url: https://github.com/zsh-users/zsh-autosuggestions.git
                ref: #{"B" * 40}
              - name: highlight
                url: https://github.com/zsh-users/zsh-syntax-highlighting
                ref: #{"c" * 40}
            themes:
              - url: https://github.com/romkatv/powerlevel10k
                ref: #{"d" * 40}
        STEP

      result.errors.should be_empty
      step = result.step("omz").as(Fluxion::OhMyZshStep)
      step.keep_zshrc?.should be_false
      step.custom_dir.should eq(File.join(Fluxion::Host.home, ".zsh-custom"))
      step.addons.map(&.name).should eq(["zsh-autosuggestions", "highlight", "powerlevel10k"])
      step.addons.map(&.kind.directory).should eq(["plugins", "plugins", "themes"])
      step.addons.first.ref.should eq("b" * 40)
    end

    it "keeps an existing zshrc unless told otherwise" do
      result = parse_step("- name: omz\n  kind: oh-my-zsh\n  spec:\n    revision: #{"a" * 40}\n    sha256: #{SHA}\n")
      result.step("omz").as(Fluxion::OhMyZshStep).keep_zshrc?.should be_true
    end

    it "requires a full commit for an oh-my-zsh plugin" do
      result = parse_step(<<-STEP)
        - name: omz
          kind: oh-my-zsh
          spec:
            revision: #{"a" * 40}
            sha256: #{SHA}
            plugins:
              - url: https://github.com/zsh-users/zsh-autosuggestions
                ref: master
        STEP

      message = result.error_messages.find!(&.includes?("plugins[0].ref"))
      message.should contain("full 40-character commit")
      message.should contain("fluxion pin")
    end

    it "requires a lock file when locked is set" do
      result = parse_step(<<-STEP)
        - name: binaries
          kind: binstaller-profile
          spec:
            config: ~/.config/binstaller/config.yaml
            locked: true
        STEP

      result.error_messages.any?(&.includes?("locked is true")).should be_true
    end

    it "rejects an inline binstaller profile" do
      result = parse_step(<<-STEP)
        - name: binaries
          kind: binstaller-profile
          spec:
            config:
              apiVersion: binstaller.io/v1alpha1
        STEP

      message = result.error_messages.find!(&.includes?("not an inline object"))
      message.should contain("binstaller owns that schema")
    end
  end
end

# `confirm` decides whether an item needs `apply --yes`. It accepts a boolean
# shorthand or a string carrying its own wording, and no spec parsed it from
# YAML — which is how `confirm: false` came to mean the opposite of what it
# says.
private def command_step(confirm : String) : Fluxion::ShellCommandStep
  result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS), ProfileHelpers.fedora_host)
    - name: risky
      kind: commands
      spec:
        commands:
          - run: rm -rf /var/cache/thing
            confirm: #{confirm}
    STEPS

  result.errors.should be_empty
  result.step("risky").as(Fluxion::ShellCommandStep)
end

describe "a shell command's confirm field" do
  it "asks with generic wording for `confirm: true`" do
    item = command_step("true").commands.first
    item.confirmation_required?.should be_true
    item.confirm.should eq("confirm")
  end

  it "does not ask for `confirm: false`" do
    # The whole point of writing it is to say "do not stop for this one".
    command_step("false").commands.first.confirmation_required?.should be_false
  end

  it "keeps a string as its own wording" do
    item = command_step(%("really delete the cache?")).commands.first
    item.confirmation_required?.should be_true
    item.confirm.should eq("really delete the cache?")
  end

  it "reads the YAML 1.1 words as the flag they have always been" do
    # The profile parser keeps `yes` and `no` as the words that were written,
    # so that an argv holding one is not rewritten; here they still have to
    # mean what they say, and `confirm: no` above all.
    command_step("yes").commands.first.confirm.should eq("confirm")
    command_step("no").commands.first.confirmation_required?.should be_false
    command_step("off").commands.first.confirmation_required?.should be_false
  end

  it "rejects a value that is neither a boolean nor a non-blank string" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS), ProfileHelpers.fedora_host)
      - name: risky
        kind: commands
        spec:
          commands:
            - run: rm -rf /var/cache/thing
              confirm: []
      STEPS

    result.error_messages.any?(&.includes?("must be a boolean or non-blank string")).should be_true
  end
end

private def step_errors(steps : String) : Array(String)
  ProfileHelpers.parse(ProfileHelpers.manifest(steps), ProfileHelpers.fedora_host).error_messages
end

describe "what a commands item runs" do
  it "hands the program the words that were written" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS), ProfileHelpers.fedora_host)
      - name: radio
        kind: commands
        spec:
          commands:
            - [nmcli, radio, wifi, off]
            - {argv: [timedatectl, set-local-rtc, no]}
            - {command: tail, args: [-n, +3, 1_000]}
            - {run: [xset, s, on]}
      STEPS

    result.error_messages.should be_empty
    result.step("radio").as(Fluxion::ShellCommandStep).commands.map(&.argv).should eq([
      %w[nmcli radio wifi off], %w[timedatectl set-local-rtc no], %w[tail -n +3 1_000], %w[xset s on],
    ])
  end

  it "refuses a null in an argv instead of leaving the argument out" do
    # `[ls, -la, ~]` used to run `ls -la`.
    errors = step_errors(<<-STEPS)
      - name: listing
        kind: commands
        spec:
          commands:
            - [ls, -la, ~]
            - {name: second, run: [ls, null]}
      STEPS

    errors.join('\n').should contain("commands[0][2]: must be a string")
    errors.join('\n').should contain("commands[1].run[1]: must be a string")
  end

  it "refuses two spellings of the command on one item" do
    errors = step_errors(<<-STEPS)
      - name: twice
        kind: commands
        spec:
          commands:
            - {name: a, argv: [echo, a], command: echo}
            - {name: b, shellCommand: "echo a", run: "echo b"}
      STEPS

    errors.join('\n').should contain("commands[0]: says what to run 2 times: argv, command")
    errors.join('\n').should contain("commands[1]: says what to run 2 times: shellCommand, run")
  end

  it "refuses args beside anything but command" do
    # `{argv: [pacman, -S, --needed], args: [git]}` ran pacman with no target.
    errors = step_errors(<<-STEPS)
      - name: stray
        kind: commands
        spec:
          commands:
            - {name: a, argv: [echo, a], args: [b]}
            - {name: b, run: make, args: [install]}
      STEPS

    errors.join('\n').should contain("commands[0].args: is only read beside command (append the arguments to argv)")
    errors.join('\n').should contain("commands[1].args: is only read beside command (append the arguments to run)")
  end
end

describe "a shell-scripts spec that lists scripts" do
  it "refuses the item fields nothing reads there" do
    # Each of these validated and did nothing: the guard guarded nothing,
    # `sudo` ran nothing as root and `confirm` asked for nothing.
    errors = step_errors(<<-STEPS)
      - name: setup
        kind: shell-scripts
        spec:
          when: {distribution: fedora}
          sudo: true
          confirm: true
          timeout: 45m
          env: {MODE: prod}
          creates: /nonexistent
          content: echo hi
          scripts:
            - {content: "echo a", shell: sh}
      STEPS

    %w[when sudo confirm timeout env creates content].each do |field|
      errors.join('\n').should contain("steps[0].spec.#{field}: applies to a single script written on the spec")
    end
    errors.find!(&.includes?("spec.when")).should contain("write when on the step, beside kind")
  end

  it "still takes the step's shell and workingDir as defaults for the list" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS), ProfileHelpers.fedora_host)
      - name: setup
        kind: shell-scripts
        spec:
          shell: bash
          workingDir: /tmp
          scripts:
            - {content: "echo a"}
      STEPS

    result.error_messages.should be_empty
    result.step("setup").as(Fluxion::ShellScriptStep).scripts.first.working_dir.should eq("/tmp")
  end

  it "still reads every item field for one script written on the spec" do
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS), ProfileHelpers.fedora_host)
      - name: setup
        kind: shell-scripts
        spec:
          shell: sh
          content: echo hi
          sudo: true
          timeout: 45m
      STEPS

    result.error_messages.should be_empty
    script = result.step("setup").as(Fluxion::ShellScriptStep).scripts.first
    script.sudo?.should be_true
    script.timeout.should eq(45.minutes)
  end
end

describe "exports written without a list" do
  it "exports one path or one file as it does a list of one" do
    # The schema has always accepted the scalar; the parser read nothing from
    # it, so the step exported nothing and the next one could not find the tool.
    result = ProfileHelpers.parse(ProfileHelpers.manifest(<<-STEPS), ProfileHelpers.fedora_host)
      - name: go
        kind: commands
        spec:
          commands: ["true"]
          exports:
            path: ~/.go/bin
            source: ~/.go/env.sh
      STEPS

    result.error_messages.should be_empty
    exports = result.step("go").as(Fluxion::ShellCommandStep).exports
    exports.path.should eq([File.join(Fluxion::Host.home, ".go", "bin")])
    exports.files.should eq([File.join(Fluxion::Host.home, ".go", "env.sh")])
  end
end
