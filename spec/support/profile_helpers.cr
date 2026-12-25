require "file_utils"

# Writes a profile to a temporary directory and parses it, so specs can state
# the YAML they mean instead of maintaining fixture files.
module ProfileHelpers
  extend self

  record Parsed,
    profile : Fluxion::Profile,
    diagnostics : Array(Fluxion::Diagnostic) do
    def errors : Array(Fluxion::Diagnostic)
      diagnostics.select(&.error?)
    end

    def warnings : Array(Fluxion::Diagnostic)
      diagnostics.select(&.warning?)
    end

    def error_messages : Array(String)
      errors.map(&.to_s)
    end

    def step(name : String) : Fluxion::Step
      profile.steps.find! { |step| step.name == name }
    end
  end

  def parse(yaml : String, host : Fluxion::HostFacts = Fluxion::HostFacts.new, filename : String = "profile.yaml") : Parsed
    # Through the loader the CLI uses, so a spec sees shorthand expanded and
    # several documents composed exactly as a user would.
    with_profile(yaml, filename) do |path|
      loaded = Fluxion::Config::Loader.load_composed([path], host)
      Parsed.new(loaded.profile, loaded.diagnostics)
    end
  end

  def with_profile(yaml : String, filename : String = "profile.yaml", & : String -> T) : T forall T
    directory = File.tempname("fluxion-spec")
    Dir.mkdir_p(directory)
    begin
      path = File.join(directory, filename)
      File.write(path, yaml)
      yield path
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  # Writes several files into one temporary directory — a profile, its
  # overlays, the host files it includes — and yields the directory. Keys are
  # paths relative to it and may name subdirectories.
  def with_files(files : Hash(String, String), & : String -> T) : T forall T
    directory = File.tempname("fluxion-spec")
    begin
      files.each do |name, body|
        path = File.join(directory, name)
        Dir.mkdir_p(File.dirname(path))
        File.write(path, body)
      end
      yield directory
    ensure
      FileUtils.rm_rf(directory)
    end
  end

  # Loads the profile composed from `paths` (relative to the directory the
  # files were written in) the way the CLI does for `-c`.
  def compose(files : Hash(String, String), paths : Array(String) = ["."],
              host : Fluxion::HostFacts = arch_host) : Parsed
    with_files(files) do |directory|
      resolved = paths.map { |path| path == "." ? directory : File.join(directory, path) }
      loaded = Fluxion::Config::Loader.load_composed(resolved, host)
      # The temporary directory is noise in an assertion.
      diagnostics = loaded.diagnostics.map do |found|
        Fluxion::Diagnostic.new(found.severity, found.path.gsub(directory + "/", ""),
          found.message.gsub(directory + "/", ""), found.hint.try(&.gsub(directory + "/", "")))
      end
      Parsed.new(loaded.profile, diagnostics)
    end
  end

  # A host that matches nothing, so `when` behaviour is deterministic in specs
  # rather than depending on the machine running them.
  def unknown_host : Fluxion::HostFacts
    Fluxion::HostFacts.new
  end

  def fedora_host : Fluxion::HostFacts
    Fluxion::HostFacts.new(
      distribution: Fluxion::Distribution::Fedora,
      family: Fluxion::OsFamily::Fedora,
      distribution_id: "fedora",
      version: "44",
      architecture: Fluxion::Architecture::Amd64,
    )
  end

  def arch_host : Fluxion::HostFacts
    Fluxion::HostFacts.new(
      distribution: Fluxion::Distribution::Arch,
      family: Fluxion::OsFamily::Arch,
      distribution_id: "arch",
      architecture: Fluxion::Architecture::Amd64,
    )
  end

  # A minimal valid profile with `body` spliced in as one phase's step list.
  #
  # Built line by line rather than from a heredoc: the body arrives already
  # indented for readability at the call site, and re-indenting it inside a
  # heredoc makes both halves fragile.
  def manifest(body : String, distribution : String = "fedora", phase : String = "base") : String
    (manifest_header(distribution) + ["    - name: #{phase}", "      steps:"] + indent(body, 8))
      .join('\n') + '\n'
  end

  # The header every profile needs, for specs that write `spec.phases`
  # themselves because the phase is what they are testing.
  def manifest_phases(body : String, distribution : String = "fedora") : String
    (manifest_header(distribution) + indent(body, 4)).join('\n') + '\n'
  end

  private def manifest_header(distribution : String) : Array(String)
    [
      "apiVersion: initkit.io/v1alpha1",
      "kind: WorkstationProfile",
      "metadata:",
      "  name: test",
      "spec:",
      "  target:",
      "    os:",
      "      distribution: #{distribution}",
      "  phases:",
    ]
  end

  # Re-indents a fragment to `spaces`, normalising whatever indentation the
  # call site used so specs can lay their YAML out however reads best.
  private def indent(body : String, spaces : Int32) : Array(String)
    lines = body.lines.map(&.rstrip).reject(&.empty?)
    return lines if lines.empty?

    common = lines.min_of { |line| line.size - line.lstrip.size }
    lines.map { |line| (" " * spaces) + line[common..] }
  end
end
