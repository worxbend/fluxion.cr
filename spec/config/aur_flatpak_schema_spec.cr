require "../spec_helper"

# The fields the AUR and Flatpak kinds read from a profile.

private SHA = "a" * 64

private def arch(steps : String) : ProfileHelpers::Parsed
  ProfileHelpers.parse(ProfileHelpers.manifest(steps, distribution: "arch"), ProfileHelpers.arch_host)
end

describe "flatpak scope" do
  it "reads scope on flatpak-packages and on flatpak-remote" do
    result = arch(<<-STEPS)
      - name: flathub
        kind: flatpak-remote
        spec:
          remote: flathub
          url: https://flathub.org/repo/flathub.flatpakrepo
          scope: user
          checksum: {algorithm: sha256, value: #{SHA}}
      - name: apps
        kind: flatpak-packages
        spec:
          scope: user
          apps: [org.gimp.GIMP]
      STEPS

    result.errors.should be_empty
    result.step("flathub").as(Fluxion::FlatpakRemoteStep).scope.should eq(Fluxion::FlatpakScope::User)
    result.step("apps").as(Fluxion::FlatpakStep).scope.should eq(Fluxion::FlatpakScope::User)
  end

  it "defaults to system for both" do
    result = arch(<<-STEPS)
      - name: flathub
        kind: flatpak-remote
        spec:
          remote: flathub
          url: https://flathub.org/repo/flathub.flatpakrepo
          checksum: {algorithm: sha256, value: #{SHA}}
      - name: apps
        kind: flatpak-packages
        spec:
          apps: [org.gimp.GIMP]
      STEPS

    result.errors.should be_empty
    result.step("flathub").as(Fluxion::FlatpakRemoteStep).scope.should eq(Fluxion::FlatpakScope::System)
    result.step("apps").as(Fluxion::FlatpakStep).scope.should eq(Fluxion::FlatpakScope::System)
  end

  it "still reads the remote's old `system: false`" do
    result = arch(<<-STEPS)
      - name: flathub
        kind: flatpak-remote
        spec:
          remote: flathub
          url: https://flathub.org/repo/flathub.flatpakrepo
          system: false
          checksum: {algorithm: sha256, value: #{SHA}}
      STEPS

    result.errors.should be_empty
    result.step("flathub").as(Fluxion::FlatpakRemoteStep).scope.should eq(Fluxion::FlatpakScope::User)
  end

  it "rejects a scope that is neither, and one that contradicts `system`" do
    result = arch(<<-STEPS)
      - name: apps
        kind: flatpak-packages
        spec:
          scope: everyone
          apps: [org.gimp.GIMP]
      - name: flathub
        kind: flatpak-remote
        spec:
          remote: flathub
          url: https://flathub.org/repo/flathub.flatpakrepo
          scope: user
          system: true
          checksum: {algorithm: sha256, value: #{SHA}}
      STEPS

    messages = result.error_messages.join('\n')
    messages.should contain("unsupported Flatpak scope 'everyone'")
    messages.should contain("contradicts system: true")
  end

  it "warns when a step installs from a remote the profile declares in the other installation only" do
    result = arch(<<-STEPS)
      - name: flathub
        kind: flatpak-remote
        spec:
          remote: flathub
          url: https://flathub.org/repo/flathub.flatpakrepo
          scope: system
          checksum: {algorithm: sha256, value: #{SHA}}
      - name: apps
        kind: flatpak-packages
        spec:
          scope: user
          apps: [org.gimp.GIMP]
      - name: more-apps
        kind: flatpak-packages
        spec:
          remote: elsewhere
          scope: user
          apps: [org.example.App]
      STEPS

    result.errors.should be_empty
    warnings = result.warnings.map(&.to_s)
    warnings.size.should eq(1)
    warnings.first.should contain("installs for the user from remote 'flathub', which this profile adds system-wide only")
  end

  it "reads a per-application timeout" do
    result = arch(<<-STEPS)
      - name: apps
        kind: flatpak-packages
        spec:
          timeout: 3h
          apps: [org.gimp.GIMP]
      STEPS

    result.step("apps").as(Fluxion::FlatpakStep).timeout.should eq(3.hours)
  end
end

describe "aur-packages" do
  it "reads a per-package timeout, and leaves the default to the manager without one" do
    result = arch(<<-STEPS)
      - name: slow
        kind: aur-packages
        spec:
          packageManager: paru
          timeout: 6h
          packages: [chromium-git]
      - name: usual
        kind: aur-packages
        spec:
          packageManager: yay
          packages: [yay-bin]
      - name: repo
        kind: pacman-packages
        spec:
          packages: [git]
      STEPS

    result.errors.should be_empty
    result.step("slow").as(Fluxion::PackagesStep).install_timeout.should eq(6.hours)
    result.step("usual").as(Fluxion::PackagesStep).install_timeout.should eq(2.hours)
    # pacman's own default is as long: one package can be gigabytes.
    result.step("repo").as(Fluxion::PackagesStep).install_timeout.should eq(2.hours)
  end
end

describe "aur-helper" do
  it "defaults to paru and its -bin package" do
    result = arch(<<-STEPS)
      - name: helper
        kind: aur-helper
        spec: {}
      STEPS

    result.errors.should be_empty
    step = result.step("helper").as(Fluxion::AurHelperStep)
    step.helper.should eq(Fluxion::PackageManager::Paru)
    step.package.should eq("paru-bin")
    step.clone_url.should eq("https://aur.archlinux.org/paru-bin.git")
    step.items.map(&.key).should eq(["paru"])
  end

  it "reads the helper, the package to build, a pinned commit and a timeout" do
    commit = "0123456789abcdef0123456789abcdef01234567"
    result = arch(<<-STEPS)
      - name: helper
        kind: aur-helper
        spec:
          helper: yay
          package: yay
          commit: #{commit}
          timeout: 1h
      STEPS

    result.errors.should be_empty
    step = result.step("helper").as(Fluxion::AurHelperStep)
    step.helper.should eq(Fluxion::PackageManager::Yay)
    step.package.should eq("yay")
    step.commit.should eq(commit)
    step.timeout.should eq(1.hour)
  end

  it "rejects a helper that is not one, a package name that could bend the URL, and a short commit" do
    result = arch(<<-STEPS)
      - name: one
        kind: aur-helper
        spec:
          helper: pacman
      - name: two
        kind: aur-helper
        spec:
          package: ../evil
          commit: abc123
      STEPS

    messages = result.error_messages.join('\n')
    messages.should contain("unsupported AUR helper 'pacman'")
    messages.should contain("is not an AUR package name")
    messages.should contain("must be an exact 40-hex commit")
  end

  it "re-runs when the package or the pin changes" do
    bin = Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Paru)
    source = Fluxion::AurHelperStep.new("helper", Fluxion::PackageManager::Paru, "paru")

    bin.content_digest.should_not eq(source.content_digest)
  end
end

describe Fluxion::FlatpakRef do
  it "splits a reference into id, architecture and branch" do
    {"org.gimp.GIMP"                           => {"org.gimp.GIMP", nil, nil},
     "org.freedesktop.Platform//24.08"         => {"org.freedesktop.Platform", nil, "24.08"},
     "org.freedesktop.Platform/x86_64/24.08"   => {"org.freedesktop.Platform", "x86_64", "24.08"},
     "runtime/org.freedesktop.Platform//24.08" => {"org.freedesktop.Platform", nil, "24.08"},
     "app/org.gimp.GIMP/x86_64/stable"         => {"org.gimp.GIMP", "x86_64", "stable"},
    }.each do |reference, expected|
      ref = Fluxion::FlatpakRef.parse(reference)
      {ref.id, ref.arch, ref.branch}.should eq(expected)
    end
  end
end
