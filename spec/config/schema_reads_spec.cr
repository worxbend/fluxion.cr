require "../spec_helper"

# The schema tables (`Config::Schema`) say what a profile may contain; the
# parsers say what is read. Nothing in the compiler ties the two together, so
# this does, over every profile the project ships and every example in the
# schema reference:
#
# - a parser that looks up a key the tables omit would make every profile
#   using that key fail with "unknown field";
# - a key the tables accept and no parser ever looks up is a setting that
#   validates and does nothing.
private def corpus : Array({String, String})
  root = File.expand_path(File.join(__DIR__, "..", ".."))
  profiles = Dir.glob(File.join(root, "examples", "*.yaml")).sort.map { |path| {File.basename(path), File.read(path)} }

  # The same blocks `docs_examples_spec` validates.
  current = nil.as(Array(String)?)
  start = 0
  File.read_lines(File.join(root, "docs", "config-schema.md")).each_with_index(1) do |line, number|
    if current
      next current << line unless line.strip == "```"
      body = current.join('\n') + "\n"
      current = nil
      if body.starts_with?("apiVersion:") && !body.includes?("kind: ProfileOverlay")
        profiles << {"config-schema.md:#{start}", body}
      elsif body.starts_with?("- name:") && body.includes?("\n  kind:")
        profiles << {"config-schema.md:#{start}", ProfileHelpers.manifest(body)}
      end
    elsif line.strip == "```yaml"
      current = [] of String
      start = number + 1
    end
  end
  profiles << {"forms the reference does not show", ProfileHelpers.manifest(UNSHOWN_FORMS)}
end

# Accepted spellings that no example above happens to use.
private UNSHOWN_FORMS = <<-STEPS
  - name: one-script-on-the-spec
    kind: shell-scripts
    when:
      distribution: {equals: fedora}
      architecture: {value: amd64}
    spec:
      name: only
      shell: sh
      content: echo hi
      args: [a]
      env: {A: b}
      sudo: false
      confirm: false
      creates: /nonexistent
      unless: "false"
      timeout: 5m
      allowedExitCodes: [0]
      when: {distribution: fedora}
  - name: a-local-script
    kind: shell-scripts
    spec:
      script: ./a.sh
      timeoutSeconds: 30
  - name: a-remote-script
    kind: shell-scripts
    spec:
      url: https://example.com/a.sh
      sha256: 0000000000000000000000000000000000000000000000000000000000000000
  STEPS

# Lookups of a key the mapping's own table omits, each for a reason.
private READ_TO_BE_REFUSED = {
  # Reserved: looked up so that they can be refused by name.
  "when" => %w[files vars expression],
  # One reader serves every package kind; on the kinds without removal the
  # field check has already refused the key.
  "packages spec" => %w[state],
  # The scope reader is shared with flatpak-remote, which does take `system`.
  "flatpak-packages spec" => %w[system],
}

# Declared and deliberately given no meaning: an annotation for people and
# for other tools.
private ANNOTATIONS = ["metadata: labels"]

private def audits : Array({String, Fluxion::Config::ReadAudit})
  corpus.map do |name, body|
    audit = Fluxion::Config::ReadAudit.record do
      # The diagnostics do not matter here: a placeholder digest or a missing
      # file stops nothing from being looked up.
      Fluxion::Config::Loader.load_string(body, Dir.tempdir, name, ProfileHelpers.fedora_host) rescue nil
    end
    {name, audit}
  end
end

describe "the schema tables and the parsers" do
  recorded = audits

  it "has a corpus that reaches every step kind" do
    labels = recorded.flat_map { |_, audit| audit.checked.values.map(&.label) }.to_set
    Fluxion::Config::Schema::STEP_SPECS.each_value do |fields|
      labels.should contain(fields.label)
    end
  end

  it "never looks up a key the schema does not declare for that mapping" do
    undeclared = recorded.flat_map do |name, audit|
      audit.reads.compact_map do |path, key|
        fields = audit.checked[path]?
        next unless fields && fields[key].nil?
        next if READ_TO_BE_REFUSED[fields.label]?.try(&.includes?(key))
        "#{name}: #{path} is read for '#{key}', which #{fields.label} does not declare"
      end
    end

    undeclared.uniq.should be_empty
  end

  it "looks up every key the schema declares" do
    declared = {} of String => Set(String)
    read = {} of String => Set(String)
    recorded.each do |_, audit|
      audit.checked.each do |path, fields|
        declared[fields.label] ||= fields.fields.keys.to_set
        seen = (read[fields.label] ||= Set(String).new)
        audit.reads.each do |read_path, key|
          next unless read_path == path
          seen << (fields.aliases[key]? || key)
        end
      end
    end

    never = declared.flat_map { |label, keys| (keys - read[label]).map { |key| "#{label}: #{key}" } }
    (never - ANNOTATIONS).sort.should be_empty
  end
end
