require "../spec_helper"

# The header's trailing space is the point, so the text is built from lines
# rather than written as a heredoc an editor would tidy.
private STOCK = [
  "[options]",
  "HoldPkg     = pacman glibc",
  "SigLevel    = Required DatabaseOptional",
  "",
  "# CachyOS writes its headers with a trailing space.",
  "[cachyos-v3] ",
  "Include = /etc/pacman.d/cachyos-v3-mirrorlist",
  "",
  "[core]",
  "Include = /etc/pacman.d/mirrorlist",
  "",
  "# An example the distribution leaves commented out.",
  "#[custom]",
  "#Server = file:///home/custompkgs",
  "",
].join('\n')

private def conf(text : String = STOCK) : Fluxion::Executor::PacmanConf
  Fluxion::Executor::PacmanConf.new(text)
end

private def directive(key : String, value : String) : Fluxion::Executor::PacmanConf::Directive
  Fluxion::Executor::PacmanConf::Directive.new(key, value)
end

describe Fluxion::Executor::PacmanConf do
  describe "#repository?" do
    it "finds a header that carries trailing whitespace" do
      conf.repository?("cachyos-v3").should be_true
    end

    it "does not take a commented-out header for a repository" do
      conf.repository?("custom").should be_false
    end

    it "does not take the options section for a repository" do
      conf.repository?("options").should be_false
    end
  end

  describe "#directives" do
    it "reads a section's directives without their spacing or comments" do
      text = "[options]\n\n[extra]\n  SigLevel=Required   # signed packages\n# Server = https://old\nServer = https://a/$repo\n"

      conf(text).directives("extra").should eq([
        directive("SigLevel", "Required"),
        directive("Server", "https://a/$repo"),
      ])
    end

    it "answers nil for a repository that is not there" do
      conf.directives("chaotic-aur").should be_nil
    end

    it "answers nil for a repository that is there twice" do
      conf("[a]\nServer = https://one\n[a]\nServer = https://two\n").directives("a").should be_nil
    end
  end

  describe "#with_repository" do
    it "appends a new repository after everything else, on lines of its own" do
      edited = conf("[options]\nHoldPkg = pacman").with_repository("chaotic-aur",
        [directive("Server", "https://cdn/$repo/$arch")])

      edited.should eq("[options]\nHoldPkg = pacman\n\n[chaotic-aur]\nServer = https://cdn/$repo/$arch\n")
    end

    it "leaves every existing line exactly as it was" do
      edited = conf.with_repository("chaotic-aur", [directive("Include", "/etc/pacman.d/chaotic-mirrorlist")])

      edited.should start_with(STOCK)
      edited.should end_with("\n[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist\n")
    end

    it "rewrites an existing section where it stands, keeping its priority" do
      edited = conf.with_repository("cachyos-v3", [directive("Server", "https://mirror/$repo")])

      edited.should contain("# CachyOS writes its headers with a trailing space.\n[cachyos-v3]\nServer = https://mirror/$repo\n\n[core]\n")
      edited.should_not contain("cachyos-v3-mirrorlist")
      conf(edited).directives("core").should eq([directive("Include", "/etc/pacman.d/mirrorlist")])
    end

    it "folds a repository that was there twice into one section" do
      edited = conf("[a]\nServer = https://one\n\n[b]\nServer = https://b\n\n[a]\nServer = https://two\n")
        .with_repository("a", [directive("Server", "https://new")])

      edited.should eq("[a]\nServer = https://new\n\n[b]\nServer = https://b\n")
    end
  end

  describe "#without_repository" do
    it "removes the section and nothing around it" do
      edited = conf.without_repository("cachyos-v3")

      edited.should_not contain("cachyos-v3")
      edited.should contain("# CachyOS writes its headers with a trailing space.\n\n[core]\n")
      edited.should contain("# An example the distribution leaves commented out.\n#[custom]\n")
      conf(edited).repository?("core").should be_true
    end

    it "keeps a comment that follows the section's last directive" do
      edited = conf("[a]\nServer = https://a\n\n# about b\n[b]\nServer = https://b\n").without_repository("a")

      edited.should eq("\n# about b\n[b]\nServer = https://b\n")
    end

    it "returns the text untouched when there is nothing to remove" do
      conf.without_repository("chaotic-aur").should be(STOCK)
    end
  end
end
