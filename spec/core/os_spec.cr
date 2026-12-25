require "../spec_helper"

describe Fluxion::Distribution do
  it "maps Arch derivatives onto Arch" do
    %w[endeavouros manjaro cachyos garuda].each do |id|
      Fluxion::Distribution.from_config?(id).should eq(Fluxion::Distribution::Arch)
    end
  end

  it "maps Ubuntu derivatives onto Ubuntu" do
    Fluxion::Distribution.from_config?("pop").should eq(Fluxion::Distribution::Ubuntu)
    Fluxion::Distribution.from_config?("linuxmint").should eq(Fluxion::Distribution::Ubuntu)
  end

  it "reports opensuse without an underscore" do
    Fluxion::Distribution::OpenSuse.config_name.should eq("opensuse")
  end

  it "returns nil for an unknown id rather than raising" do
    Fluxion::Distribution.from_config?("plan9").should be_nil
    Fluxion::Distribution.from_config?(nil).should be_nil
  end

  it "groups Ubuntu and Debian into one family" do
    Fluxion::Distribution::Ubuntu.family.should eq(Fluxion::OsFamily::Debian)
    Fluxion::Distribution::Debian.family.should eq(Fluxion::OsFamily::Debian)
  end

  it "accepts every AUR helper on Arch" do
    managers = Fluxion::Distribution::Arch.package_managers
    managers.should contain(Fluxion::PackageManager::Pacman)
    managers.should contain(Fluxion::PackageManager::Paru)
    managers.should contain(Fluxion::PackageManager::Yay)
  end

  it "does not accept dnf on Debian" do
    Fluxion::Distribution::Debian.package_managers.should_not contain(Fluxion::PackageManager::Dnf)
  end
end

describe Fluxion::Architecture do
  it "normalizes the common uname spellings" do
    Fluxion::Architecture.from_config?("x86_64").should eq(Fluxion::Architecture::Amd64)
    Fluxion::Architecture.from_config?("aarch64").should eq(Fluxion::Architecture::Arm64)
  end
end

describe Fluxion::HostFacts do
  it "answers to its own ID and to the base distribution it maps to" do
    cachyos = Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, distribution_id: "cachyos")
    cachyos.distribution_names.should eq(%w[cachyos arch])

    Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch, distribution_id: "arch")
      .distribution_names.should eq(%w[arch])
    Fluxion::HostFacts.new.distribution_names.should be_empty
  end
end

describe Fluxion::TargetOs do
  it "differs from a host of another distribution, but not from one it cannot identify" do
    target = Fluxion::TargetOs.new(Fluxion::Distribution::Fedora)

    target.differs_from?(Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Arch)).should be_true
    target.differs_from?(Fluxion::HostFacts.new(distribution: Fluxion::Distribution::Fedora)).should be_false
    target.differs_from?(Fluxion::HostFacts.new).should be_false
  end
end
