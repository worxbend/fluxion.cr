require "../spec_helper"

private record Invocation, exit_code : Fluxion::CLI::ExitCode, stdout : String, stderr : String

private def invoke(arguments : Array(String), host : Fluxion::HostFacts = ProfileHelpers.arch_host) : Invocation
  output = IO::Memory.new
  errors = IO::Memory.new
  code = Fluxion::CLI::Style.with_color(false) do
    deps = Fluxion::CLI::Deps.new(host_facts: host)
    Fluxion::CLI::App.new(Fluxion::CLI::GlobalOptions.new, output, errors, deps).run(arguments)
  end
  Invocation.new(code, output.to_s, errors.to_s)
end

private BASE = <<-YAML
  apiVersion: fluxion.dev/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: rendered
  spec:
    vars:
      token: ${FLUXION_SPEC_UNSET_TOKEN}
    steps:
      - pacman-packages: [git]
      - name: version
        file-writes:
          - destination: /etc/app.conf
            content: v=1.20
            mode: 0644

  YAML

private LAPTOP = <<-YAML
  apiVersion: fluxion.dev/v1alpha1
  kind: ProfileOverlay
  metadata:
    name: laptop
  spec:
    when: {chassis: laptop}
    steps:
      - name: power
        pacman-packages: [tlp]

  YAML

private EXTRA = <<-YAML
  apiVersion: fluxion.dev/v1alpha1
  kind: ProfileOverlay
  metadata:
    name: extra
  spec:
    steps:
      - name: default-pacman-packages
        spec:
          packages: [zsh]

  YAML

describe Fluxion::CLI::RenderCommand do
  it "prints the long form of a profile written in shorthand" do
    ProfileHelpers.with_files({"base.yaml" => BASE}) do |directory|
      result = invoke(["render", "--no-origins", "-c", File.join(directory, "base.yaml")])
      rendered = YAML.parse(result.stdout)

      rendered["spec"]["phases"][0]["name"].should eq("default")
      step = rendered["spec"]["phases"][0]["steps"][0]
      step["name"].should eq("default-pacman-packages")
      step["kind"].should eq("pacman-packages")
      step["spec"]["packages"].as_a.map(&.as_s).should eq(%w[git])
      rendered["spec"].as_h.has_key?(YAML::Any.new("steps")).should be_false
    end
  end

  it "leaves variables and literal scalars exactly as written" do
    ProfileHelpers.with_files({"base.yaml" => BASE}) do |directory|
      result = invoke(["render", "-c", File.join(directory, "base.yaml")])

      # Not substituted, so a secret never reaches the screen...
      result.stdout.should contain("token: ${FLUXION_SPEC_UNSET_TOKEN}")
      # ...and a mode stays a mode when the output is read back.
      reread = Fluxion::Config::Document.parse_all(result.stdout).first
      reread["spec"]["phases"][0]["steps"][1]["spec"]["files"][0]["mode"].should eq("0644")
      # The unresolved variable is still an error, after the document.
      result.exit_code.should eq(Fluxion::CLI::ExitCode::ConfigurationError)
      result.stderr.should contain("spec.vars.token: references unresolved variable")
    end
  end

  it "merges every -c and says where each step came from" do
    ProfileHelpers.with_files({"base.yaml" => BASE.sub("token: ${FLUXION_SPEC_UNSET_TOKEN}", "a: b"),
                               "laptop.yaml" => LAPTOP, "extra.yaml" => EXTRA}) do |directory|
      paths = %w[base.yaml laptop.yaml extra.yaml].flat_map { |name| ["-c", File.join(directory, name)] }
      result = invoke(["render"] + paths)

      result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
      header = result.stdout.lines.select(&.starts_with?('#')).join('\n').gsub(directory + "/", "")
      header.should contain("#   base.yaml  WorkstationProfile rendered")
      header.should contain("#   laptop.yaml  ProfileOverlay laptop — skipped: when.chassis")
      header.should contain("#   extra.yaml  ProfileOverlay extra")
      header.should contain("#   default/default-pacman-packages  (base.yaml)")

      packages = YAML.parse(result.stdout)["spec"]["phases"][0]["steps"][0]["spec"]["packages"]
      packages.as_a.map(&.as_s).should eq(%w[git zsh])
    end
  end

  it "renders output that loads back as the same profile" do
    ProfileHelpers.with_files({"base.yaml"  => BASE.sub("token: ${FLUXION_SPEC_UNSET_TOKEN}", "a: b"),
                               "extra.yaml" => EXTRA}) do |directory|
      rendered = invoke(["render", "-c", directory]).stdout
      composed = Fluxion::Config::Loader.load(directory, ProfileHelpers.arch_host)
      reloaded = Fluxion::Config::Loader.load_string(rendered, directory, "rendered.yaml", ProfileHelpers.arch_host)

      reloaded.steps.map(&.name).should eq(composed.steps.map(&.name))
      reloaded.items.map(&.to_s).should eq(composed.items.map(&.to_s))
    end
  end
end

describe Fluxion::CLI::SchemaCommand do
  it "prints the generated schema and needs no profile" do
    result = invoke(["schema"])

    result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
    result.stdout.should eq(Fluxion::Config::JsonSchema.generate)
    JSON.parse(result.stdout)["$schema"].should eq("http://json-schema.org/draft-07/schema#")
  end
end

describe "plan for a composed profile" do
  it "lists a skipped overlay and a removal for what they are" do
    removal = "apiVersion: fluxion.dev/v1alpha1\nkind: ProfileOverlay\nmetadata:\n  name: debloat\nspec:\n" \
              "  steps:\n    - name: debloat\n      pacman-packages: {state: absent, packages: [nano]}\n"
    ProfileHelpers.with_files({"base.yaml" => BASE.sub("token: ${FLUXION_SPEC_UNSET_TOKEN}", "a: b"),
                               "laptop.yaml" => LAPTOP, "removal.yaml" => removal}) do |directory|
      result = invoke(["plan", "--no-probe", "-c", directory])

      result.exit_code.should eq(Fluxion::CLI::ExitCode::Success)
      result.stdout.should match(/package-removal — debloat\n +\S+ remove nano +would run/)
      result.stdout.should match(/laptop +when\.chassis/)
    end
  end
end
