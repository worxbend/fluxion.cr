require "../spec_helper"

# The schema reference is only worth having while the parser agrees with it.
# Every fenced YAML block in it that is a whole profile or a list of steps is
# run through the real parser, so a field the docs show and the schema
# rejects — or a field removed from the schema and left in the docs — fails
# here rather than in front of a user.
private def yaml_blocks(path : String) : Array({Int32, String})
  blocks = [] of {Int32, String}
  current = nil.as(Array(String)?)
  start = 0
  File.read_lines(path).each_with_index(1) do |line, number|
    if current
      if line.strip == "```"
        blocks << {start, current.join('\n') + "\n"}
        current = nil
      else
        current << line
      end
    elsif line.strip == "```yaml"
      current = [] of String
      start = number + 1
    end
  end
  blocks
end

# Field-shape complaints only: a docs example uses placeholder digests,
# files that do not exist and hosts that are not this one, none of which is
# what this spec is about.
private def schema_errors(diagnostics : Array(Fluxion::Diagnostic)) : Array(String)
  diagnostics.select(&.error?).map(&.to_s).select do |message|
    message.includes?("unknown field") || message.includes?("must be a") ||
      message.includes?("must be true or false") || message.includes?("can never match") ||
      message.includes?("declares no condition") || message.includes?("names no value")
  end
end

describe "docs/config-schema.md" do
  path = File.expand_path(File.join(__DIR__, "..", "..", "docs", "config-schema.md"))
  blocks = yaml_blocks(path)

  it "has examples to check" do
    blocks.count { |_, body| body.starts_with?("apiVersion:") }.should be > 0
    blocks.count { |_, body| body.starts_with?("- name:") }.should be > 10
  end

  blocks.each do |line, body|
    if body.starts_with?("apiVersion:")
      it "shows a whole profile the schema accepts (line #{line})" do
        schema_errors(ProfileHelpers.parse(body, ProfileHelpers.fedora_host).diagnostics).should be_empty
      end
    elsif body.starts_with?("- name:") && body.includes?("\n  kind:")
      it "shows steps the schema accepts (line #{line})" do
        profile = ProfileHelpers.manifest(body)
        schema_errors(ProfileHelpers.parse(profile, ProfileHelpers.fedora_host).diagnostics).should be_empty
      end
    end
  end
end
