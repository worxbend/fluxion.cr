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

describe Fluxion::Executor::RootRequirement do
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
end
