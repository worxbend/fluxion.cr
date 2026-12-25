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

    it "keeps the YAML 1.1 words as the words that were written" do
      # The stock schema reads these as booleans, and a string field then
      # printed "true" or "false": `[nmcli, radio, wifi, off]` ran
      # `nmcli radio wifi false`.
      document = parse("argv: [on, off, yes, no, y, n, On, NO]")
      document["argv"].as_a.map(&.raw).should eq(%w[on off yes no y n On NO])
      YAML.parse("a: off")["a"].raw.should be_false
    end

    it "reads only true and false as booleans" do
      parse("a: true\nb: False\nc: TRUE")["a"].raw.should be_true
      parse("b: False")["b"].raw.should be_false
      parse("c: TRUE")["c"].raw.should be_true
    end

    it "keeps an integer whose text is not the number printed back" do
      # `tail -n +3` and `tail -n 3` are different commands.
      parse("a: +3")["a"].raw.should eq("+3")
      parse("a: 1_000")["a"].raw.should eq("1_000")
      parse("a: 2024_01")["a"].raw.should eq("2024_01")
    end

    it "keeps a mapping key as its text" do
      # `env: {ON: "1"}` declares a variable called ON. Keyed by `true`, no
      # reader ever found it.
      document = parse("env: {ON: a, no: b, 1: c, ~: d, 1.5: e}")
      document["env"].as_h.keys.map(&.raw).should eq(["ON", "no", "1", "~", "1.5"])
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

  describe "locations" do
    it "records the line and column of every key and list element, by its path" do
      located = Fluxion::Config::Document.parse_located(<<-YAML).first
        spec:
          phases:
            - name: base
              steps:
                - pacman-packages: [git, zsh]
        YAML

      located.locations["spec"].should eq({1, 1})
      located.locations["spec.phases[0]"].should eq({3, 7})
      located.locations["spec.phases[0].steps"].should eq({4, 7})
      located.locations["spec.phases[0].steps[0].['pacman-packages'][1]"].should eq({5, 34})
    end

    it "keeps the tables of several documents apart, with lines counted through the file" do
      first, second = Fluxion::Config::Document.parse_located("a: 1\n---\nb:\n  - x\n")

      first.locations.keys.should eq(["a"])
      second.locations.should eq({"b" => {3, 1}, "b[0]" => {4, 5}})
    end
  end

  it "returns every document so the caller can say how many it found" do
    Fluxion::Config::Document.parse_all("a: 1\n---\nb: 2\n").size.should eq(2)
    Fluxion::Config::Document.parse_all("").should be_empty
  end
end
