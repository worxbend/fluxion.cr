require "../spec_helper"

private def parse(yaml : String) : YAML::Any
  Fluxion::Config::Document.parse_all(yaml).first
end

describe Fluxion::Config::Document do
  describe "scalars a profile means literally" do
    it "keeps an unquoted octal-looking mode as the text that was written" do
      # The stock schema reads 0644 as octal 420, which then passed for the
      # mode string "420" and was applied as 0420.
      parse("mode: 0644")["mode"].raw.should eq("0644")
      parse("mode: 0600")["mode"].raw.should eq("0600")
      YAML.parse("mode: 0644")["mode"].raw.should eq(420)
    end

    it "keeps a version that looks like a float" do
      parse("version: 1.20")["version"].raw.should eq("1.20")
      parse("version: 3.10")["version"].raw.should eq("3.10")
    end

    it "keeps a date-shaped label as text rather than a Time" do
      parse("release: 2024-01-01")["release"].raw.should eq("2024-01-01")
    end

    it "keeps hexadecimal and signed zero-prefixed numbers as text" do
      parse("a: 0x1f")["a"].raw.should eq("0x1f")
      parse("a: -012")["a"].raw.should eq("-012")
    end

    it "still resolves ordinary integers, booleans and nulls" do
      document = parse("count: 44\nzero: 0\nflag: true\nnothing:\nnegative: -3")

      document["count"].raw.should eq(44)
      document["zero"].raw.should eq(0)
      document["flag"].raw.should be_true
      document["nothing"].raw.should be_nil
      document["negative"].raw.should eq(-3)
    end

    it "leaves a quoted scalar exactly as quoted" do
      parse(%(mode: "0644"))["mode"].raw.should eq("0644")
      parse(%(flag: "true"))["flag"].raw.should eq("true")
    end
  end

  describe "duplicate keys" do
    it "refuses a mapping that declares a key twice, naming the line" do
      error = expect_raises(YAML::ParseException) do
        parse("spec:\n  packages: [a]\nspec:\n  packages: [b]\n")
      end
      error.message.to_s.should contain("duplicate key 'spec' in the same mapping at line 3")
    end

    it "lets a mapping override a key it merged in" do
      document = parse(<<-YAML)
        base: &base
          shell: bash
          sudo: false
        item:
          <<: *base
          sudo: true
        YAML

      document["item"]["shell"].raw.should eq("bash")
      document["item"]["sudo"].raw.should be_true
    end

    it "keeps a declared key over a merge that follows it" do
      document = parse(<<-YAML)
        base: &base
          sudo: false
        item:
          sudo: true
          <<: *base
        YAML

      document["item"]["sudo"].raw.should be_true
    end
  end

  it "returns every document so the caller can say how many it found" do
    Fluxion::Config::Document.parse_all("a: 1\n---\nb: 2\n").size.should eq(2)
    Fluxion::Config::Document.parse_all("").should be_empty
  end
end
