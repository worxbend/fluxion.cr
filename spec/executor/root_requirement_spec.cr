require "../spec_helper"

private PROFILE = <<-YAML
  apiVersion: initkit.io/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: root-requirement-spec
  spec:
    target:
      os:
        distribution: arch
    phases:
      - name: everything
        steps:
          - name: user-command
            kind: commands
            spec:
              commands: ["true"]
          - name: sudo-marker
            kind: commands
            spec:
              commands:
                - name: mkdir
                  argv: [sudo, install, -d, /opt/x]
          - name: sudo-in-shell-text
            kind: commands
            spec:
              commands:
                - name: refresh
                  run: "test -f /x || sudo pacman -Sy"
          - name: not-sudo
            kind: commands
            spec:
              commands:
                - name: lookalike
                  run: "echo pseudo sudoku"
          - name: packages
            kind: pacman-packages
            spec:
              packages: [tree]
          - name: aur
            kind: aur-packages
            spec:
              packageManager: paru
              packages: [yay-bin]
          - name: inline-script-calls-sudo
            kind: shell-scripts
            spec:
              scripts:
                - name: inline
                  shell: bash
                  content: |
                    set -e
                    sudo systemctl daemon-reload
          - name: home-file
            kind: file-writes
            spec:
              files:
                - name: mine
                  destination: #{Dir.tempdir}/fluxion-root-requirement/not/yet/there.conf
                  content: "a=1"
          - name: system-file
            kind: file-writes
            spec:
              files:
                - name: theirs
                  destination: /proc/fluxion-root-requirement.conf
                  content: "a=1"
  YAML

private def requirement(&pending : Fluxion::StepItem -> Bool) : Fluxion::Executor::RootRequirement
  steps = ProfileHelpers.parse(PROFILE, ProfileHelpers.arch_host).profile.steps
  Fluxion::Executor::RootRequirement.of(steps, Fluxion::Executor::ExecutorRegistry.default, &pending)
end

# Steps whose need for root is written in a file of their own, not in the
# profile: a script, another tool's config.
private def steps_reading(directory : String) : Array(Fluxion::Step)
  File.write(File.join(directory, "bootstrap.sh"), "#!/bin/sh\nset -e\nsudo systemctl daemon-reload\n")
  File.write(File.join(directory, "plain.sh"), "#!/bin/sh\necho pseudo sudoku\n")
  File.write(File.join(directory, "binaries.yaml"), <<-CONFIG)
    spec:
      plan:
        - name: nvim
          spec:
            symlinks:
              - path: /usr/local/bin/nvim
                sudo: true
    CONFIG
  File.write(File.join(directory, "user-binaries.yaml"), "spec:\n  plan:\n    - name: lazygit\n")
  File.write(File.join(directory, "dotfiles.yaml"), "- shell:\n    - sudo systemctl enable --now docker\n")
  File.write(File.join(directory, "links.yaml"), "- link:\n    ~/.zshrc: zshrc\n")

  body = ProfileHelpers.manifest_phases(<<-YAML, distribution: "arch")
    - name: files
      steps:
        - name: script-file-calls-sudo
          kind: shell-scripts
          spec:
            scripts:
              - name: bootstrap
                script: #{directory}/bootstrap.sh
        - name: script-file-does-not
          kind: shell-scripts
          spec:
            scripts:
              - name: plain
                script: #{directory}/plain.sh
        - name: binaries-with-sudo-symlinks
          kind: binstaller-profile
          spec:
            config: #{directory}/binaries.yaml
        - name: binaries-in-home
          kind: binstaller-profile
          spec:
            config: #{directory}/user-binaries.yaml
        - name: dotfiles-with-a-sudo-directive
          kind: dotfiles-apply
          spec:
            configs: [#{directory}/links.yaml, #{directory}/dotfiles.yaml]
        - name: dotfiles-only-links
          kind: dotfiles-apply
          spec:
            config: #{directory}/links.yaml
        - name: helper
          kind: aur-helper
          spec:
            helper: paru
    YAML
  ProfileHelpers.parse(body, ProfileHelpers.arch_host).profile.steps
end

describe Fluxion::Executor::RootRequirement do
  it "reads the scripts and delegated configs a step only names" do
    # A `sudo` in a script file or a tool's config is in no argv of
    # Fluxion's. Unseen, it asks for the password by itself mid-run.
    directory = File.tempname("fluxion-root-requirement-files")
    Dir.mkdir_p(directory)
    begin
      found = Fluxion::Executor::RootRequirement.of(steps_reading(directory), Fluxion::Executor::ExecutorRegistry.default)

      found.steps.should eq([
        "script-file-calls-sudo",
        "binaries-with-sudo-symlinks",
        "dotfiles-with-a-sudo-directive",
        # Installed with pacman, in an argv decided only at run time.
        "helper",
      ])
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  describe ".shell_calls_sudo?" do
    it "sees sudo however a script reaches it" do
      # Each of these got no password prompt and was ended a few seconds in,
      # for trying to ask on its own.
      [
        "sudo pacman -Sy",
        %(bash -c "sudo pacman -Sy"),
        "su - builder -c 'sudo make install'",
        "/usr/bin/sudo touch /opt/x",
        "SUDO=sudo\n$SUDO touch /opt/x",
        "x=$(sudo cat /etc/shadow)",
        "test -f /x||sudo touch /x",
        "{ sudo true; }",
        "! sudo -n true",
      ].each do |text|
        Fluxion::Executor::RootRequirement.shell_calls_sudo?(text).should be_true, "missed: #{text}"
      end
    end

    it "counts the tools that call sudo for themselves" do
      ["makepkg -si", "makepkg --noconfirm -si", "yay -S foo", "cd pkg && paru -S --noconfirm bar"].each do |text|
        Fluxion::Executor::RootRequirement.shell_calls_sudo?(text).should be_true, "missed: #{text}"
      end
    end

    it "does not take a longer word, or a comment line, for a call" do
      [
        "echo pseudo sudoku",
        "cat /etc/sudoers.d/10-wheel",
        "./configure --without-sudo-support",
        "# sudo is not needed here\ntouch ~/x",
        "  # was: sudo pacman -S foo\npacman -Q foo",
        "makepkg --printsrcinfo",
        "echo yayness paruresis",
      ].each do |text|
        Fluxion::Executor::RootRequirement.shell_calls_sudo?(text).should be_false, "false alarm: #{text}"
      end
    end
  end

  describe ".config_calls_sudo?" do
    it "reads a delegated config as YAML: a sudo key, or shell that calls it" do
      Fluxion::Executor::RootRequirement.config_calls_sudo?("symlinks:\n  - path: /usr/local/bin/x\n    sudo: true\n")
        .should be_true
      Fluxion::Executor::RootRequirement.config_calls_sudo?("- shell:\n    - [sudo systemctl enable docker, Docker]\n")
        .should be_true
    end

    it "is not misled by a comment, a false, or a name" do
      Fluxion::Executor::RootRequirement.config_calls_sudo?("# sudo: true would link into /usr/local\nlinks: {}\n")
        .should be_false
      Fluxion::Executor::RootRequirement.config_calls_sudo?("symlinks:\n  - path: ~/.local/bin/x\n    sudo: false\n")
        .should be_false
      Fluxion::Executor::RootRequirement.config_calls_sudo?("- link:\n    ~/.config/sudo-notes.md: notes.md\n")
        .should be_false
    end

    it "falls back to reading text when the file is not YAML" do
      Fluxion::Executor::RootRequirement.config_calls_sudo?("key: [unclosed\n  sudo: true\n").should be_true
    end
  end

  describe "a file-writes item" do
    file = ->(destination : String, owner : String?, backup : Bool) do
      Fluxion::FileWriteItem.new("f", destination, content: "a=1", owner: owner, backup: backup)
    end

    it "needs root to be handed to another owner, wherever it lands" do
      # Where the file goes was all that was asked, so this got no password
      # prompt and failed on `sudo chown` in the middle of the run.
      pending! "root hands files over without sudo" if Fluxion::Host.root?
      destination = File.join(Dir.tempdir, "fluxion-root-requirement-owner.conf")

      Fluxion::Executor::FileWriter.escalates?(file.call(destination, "root", false)).should be_true
      Fluxion::Executor::FileWriter.escalates?(file.call(destination, nil, false)).should be_false
      Fluxion::Executor::FileWriter.escalates?(file.call(destination, Fluxion::Host.effective_uid, false)).should be_false
    end

    it "needs root where the nearest existing directory cannot be written" do
      pending! "root can write anywhere" if Fluxion::Host.root?
      Fluxion::Executor::FileWriter.escalates?(file.call("/proc/fluxion/x.conf", nil, false)).should be_true
    end
  end

  it "names the steps that need root, and only those" do
    pending! "a root user can write anywhere, so nothing is out of reach" if Fluxion::Host.root?

    found = requirement { true }

    found.needed?.should be_true
    found.steps.should eq([
      "sudo-marker",
      "sudo-in-shell-text",
      "packages",
      # An AUR helper carries no sudo marker and calls sudo itself.
      "aur",
      "inline-script-calls-sudo",
      # Nothing this user can write lies above it.
      "system-file",
    ])
  end

  it "needs nothing for a profile whose steps are all the user's own" do
    profile = ProfileHelpers.parse(PROFILE, ProfileHelpers.arch_host).profile
    own = profile.steps.select { |step| step.name.in?("user-command", "not-sudo", "home-file") }

    Fluxion::Executor::RootRequirement.of(own, Fluxion::Executor::ExecutorRegistry.default).needed?.should be_false
  end

  it "leaves out a step with nothing left to do" do
    found = requirement { |item| item.step_name != "packages" }
    found.steps.should_not contain("packages")
    found.steps.should contain("sudo-marker")
  end

  it "asks a pre-install action's packages, not the action, whether there is work" do
    body = ProfileHelpers.manifest_phases(<<-YAML, distribution: "arch")
      - name: base
        steps:
          - name: packages
            kind: pacman-packages
            spec:
              actions: [sync-upgrade]
              packages: [tree]
      YAML
    steps = ProfileHelpers.parse(body, ProfileHelpers.arch_host).profile.steps
    registry = Fluxion::Executor::ExecutorRegistry.default

    # The action is never "done"; with its one package in place it does not run.
    installed = Fluxion::Executor::RootRequirement.of(steps, registry, &.item_type.package_action?)
    installed.needed?.should be_false
    Fluxion::Executor::RootRequirement.of(steps, registry) { |item| item.key == "tree" }.needed?.should be_true
  end
end
