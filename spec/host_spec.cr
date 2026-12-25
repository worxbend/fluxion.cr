require "./spec_helper"

private def facts_for(os_release : String) : Fluxion::HostFacts
  path = File.tempname("fluxion-os-release")
  File.write(path, os_release)
  begin
    Fluxion::Host.facts(path)
  ensure
    File.delete(path)
  end
end

describe Fluxion::Host do
  describe ".facts" do
    it "keeps CachyOS's own ID beside the Arch it maps to" do
      facts = facts_for(<<-RELEASE)
        NAME="CachyOS Linux"
        PRETTY_NAME="CachyOS"
        ID=cachyos
        ID_LIKE=arch
        BUILD_ID=rolling
        RELEASE

      facts.distribution.should eq(Fluxion::Distribution::Arch)
      facts.distribution_id.should eq("cachyos")
      facts.family.should eq(Fluxion::OsFamily::Arch)
      facts.distribution_names.should eq(%w[cachyos arch])
    end

    it "maps a derivative it has no name for through ID_LIKE" do
      # Artix shares pacman and the Arch package names; without this it had a
      # family but no distribution, so every pacman step failed target checks.
      facts = facts_for("ID=artix\nID_LIKE=arch\n")

      facts.distribution.should eq(Fluxion::Distribution::Arch)
      facts.distribution_names.should eq(%w[artix arch])
    end

    it "takes the first base ID_LIKE names that it knows" do
      facts = facts_for("ID=zorin\nID_LIKE=\"ubuntu debian\"\n")
      facts.distribution.should eq(Fluxion::Distribution::Ubuntu)
    end

    it "leaves a host with no recognisable base unidentified" do
      facts = facts_for("ID=plan9\n")

      facts.distribution.should be_nil
      facts.distribution_names.should eq(%w[plan9])
    end

    it "fills in the facts that do not come from os-release" do
      facts = facts_for("ID=arch\n")

      facts.hostname.should_not be_nil
      facts.hostname.not_nil!.should_not contain(".")
      %w[none vm container].should contain(facts.virtualization)
      facts.environment["PATH"]?.should eq(ENV["PATH"]?)
    end
  end

  describe ".target_user" do
    it "falls back to the account name when USER and LOGNAME are unset" do
      saved = {"USER" => ENV["USER"]?, "LOGNAME" => ENV["LOGNAME"]?}
      ENV.delete("USER")
      ENV.delete("LOGNAME")
      begin
        expected = System::User.find_by?(id: Fluxion::LibCredentials.geteuid.to_s).try(&.username) || ""
        Fluxion::Host.target_user.should eq(expected)
      ensure
        saved.each { |name, value| value ? (ENV[name] = value) : ENV.delete(name) }
      end
    end
  end
end
