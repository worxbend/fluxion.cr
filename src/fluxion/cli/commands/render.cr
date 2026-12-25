module Fluxion::CLI
  # `fluxion render` — the one profile document Fluxion actually reads.
  #
  # A profile may be spread over several files, patched by overlays and
  # written in shorthand. This prints what all of that comes to: a single
  # `WorkstationProfile` in the long form, with every step named, which is
  # itself a valid profile. Variables are left as written — the output is the
  # profile, not one machine's reading of it, and a `${NPM_TOKEN}` stays a
  # reference instead of becoming a secret on the screen.
  class RenderCommand < Command
    def name : String
      "render"
    end

    def summary : String
      "Print the profile as one expanded document, after includes, overlays and shorthand"
    end

    def usage : String
      "fluxion render [-c PATH]... [--no-origins]"
    end

    @origins = true

    def register(parser : OptionParser) : Nil
      parser.on("--no-origins", "Leave out the comment that says which file each step came from") { @origins = false }
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      loaded = Config::Loader.load_composed(@globals.resolved_config_paths, deps.host_facts)

      print header(loaded.composition) if @origins
      puts loaded.composition.document.to_yaml

      # Rendered even when it is not valid: seeing what a broken composition
      # came to is the quickest way to find out why.
      errors = loaded.diagnostics.select(&.error?)
      return ExitCode::Success if errors.empty?
      errors.each { |diagnostic| @error_output.puts diagnostic }
      @error_output.puts Style.bold_red("Config validation failed")
      ExitCode::ConfigurationError
    end

    private def header(composition : Config::Composition) : String
      String.build do |io|
        io << "# Composed by fluxion render from:\n"
        composition.members.each { |member| io << "#   " << describe(member) << '\n' }
        steps = step_origins(composition)
        unless steps.empty?
          io << "# Steps:\n"
          steps.each { |step, label| io << "#   " << step << "  (" << label << ")\n" }
        end
      end
    end

    private def describe(member : Config::Composition::Member) : String
      line = "#{member.label}  #{member.kind} #{member.name}"
      member.skipped.try { |reason| "#{line} — skipped: #{reason}" } || line
    end

    # `phase/step` and the document that declared it, for a profile made of
    # more than one. A single file has nothing to tell apart.
    private def step_origins(composition : Config::Composition) : Array({String, String})
      found = [] of {String, String}
      phases = composition.document.dig?("spec", "phases").try(&.as_a?) || [] of YAML::Any
      phases.each_with_index do |phase, phase_index|
        steps = phase.as_h?.try(&.[YAML::Any.new("steps")]?).try(&.as_a?) || [] of YAML::Any
        steps.each_with_index do |step, step_index|
          label = composition.origins.label_of("spec.phases[#{phase_index}].steps[#{step_index}]")
          found << {"#{name_of(phase)}/#{name_of(step)}", label} if label
        end
      end
      found
    end

    private def name_of(entry : YAML::Any) : String
      entry.as_h?.try(&.[YAML::Any.new("name")]?).try(&.as_s?) || "<unnamed>"
    end
  end

  # `fluxion schema` — the JSON Schema of a profile file.
  #
  # Takes no config file: like `kinds`, the answer is a property of the
  # build. Point an editor's YAML language server at the output and it
  # completes and checks the same fields `validate` accepts.
  class SchemaCommand < Command
    def name : String
      "schema"
    end

    def summary : String
      "Print the JSON Schema for profile files, for editor completion"
    end

    def usage : String
      "fluxion schema > fluxion.schema.json"
    end

    def run(arguments : Array(String)) : ExitCode
      parse(arguments)
      print Config::JsonSchema.generate
      ExitCode::Success
    end
  end
end
