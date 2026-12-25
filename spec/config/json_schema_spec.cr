require "../spec_helper"

private COMMITTED = File.join(__DIR__, "../../schema/fluxion.v1alpha1.schema.json")

private def definitions : Hash(String, JSON::Any)
  Fluxion::Config::JsonSchema.document["definitions"].as_h
end

describe Fluxion::Config::JsonSchema do
  it "matches the schema committed for editors" do
    # The committed file is what a modeline points at. If this fails, a field
    # table changed: regenerate with `./dev fluxion schema > schema/fluxion.v1alpha1.schema.json`.
    Fluxion::Config::JsonSchema.generate.should eq(File.read(COMMITTED))
  end

  it "describes both documents a file may hold" do
    profile = definitions["WorkstationProfile"]
    overlay = definitions["ProfileOverlay"]

    profile["properties"]["kind"]["const"].should eq("WorkstationProfile")
    overlay["properties"]["kind"]["const"].should eq("ProfileOverlay")
    profile["properties"]["apiVersion"]["enum"].as_a.map(&.as_s).should eq(Fluxion::Config::Manifest::API_VERSIONS)
    profile["additionalProperties"].as_bool.should be_false
  end

  it "offers exactly the fields the strict parser accepts" do
    spec = definitions["WorkstationProfile"]["properties"]["spec"]["properties"].as_h.keys
    spec.sort.should eq(Fluxion::Config::Schema::AUTHORED_SPEC.keys.sort!)

    phase = definitions["phase"]["properties"].as_h.keys
    phase.sort.should eq(Fluxion::Config::Schema::PHASE.keys.sort!)

    Fluxion::Config::Schema::STEP_SPECS.each do |kind, fields|
      definitions["spec.#{kind}"]["properties"].as_h.keys.sort!.should eq(fields.keys.sort!)
    end
  end

  it "ties a step's spec to its kind, and accepts every kind as a shorthand key" do
    step = definitions["step"]
    kinds = Fluxion::Config::PlanKinds.ids

    step["properties"]["kind"]["enum"].as_a.map(&.as_s).should eq(kinds)
    kinds.each { |kind| step["properties"].as_h.has_key?(kind).should be_true }
    step["allOf"].as_a.map { |rule| rule["if"]["properties"]["kind"]["const"].as_s }.should eq(kinds)
    step["allOf"].as_a.first["then"]["properties"]["spec"]["$ref"].should eq("#/definitions/spec.#{kinds.first}")
  end

  it "refers to a definition that exists, everywhere" do
    references = Fluxion::Config::JsonSchema.generate.scan(/"\$ref": "#\/definitions\/([^"]+)"/).map(&.[1]).uniq!
    (references - definitions.keys).should be_empty
  end

  it "sends every when block to the one when definition" do
    definitions["phase"]["properties"]["when"]["$ref"].should eq("#/definitions/when")
    definitions["when"]["properties"]["oneOf"]["items"]["$ref"].should eq("#/definitions/when")
    definitions["spec.commands"]["properties"]["commands"]["items"]["anyOf"][1]["properties"]["when"]["$ref"]
      .should eq("#/definitions/when")
  end
end
