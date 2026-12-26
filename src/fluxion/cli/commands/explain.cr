module Fluxion::CLI
  # `fluxion explain` — why one phase or item would run or skip.
  class ExplainCommand < ReportingCommand
    def name : String
      "explain"
    end

    def summary : String
      "Explain a kind's fields, or why a phase or item would run or skip"
    end

    def usage : String
      "fluxion explain (KIND | TOPIC | --phase NAME | --item KEY) [-c FILE] [--format text|json]"
    end

    def positional_choices : Array(String)
      KindReference.subjects
    end

    @phase : String?
    @item : String?

    def register(parser : OptionParser) : Nil
      super
      parser.on("--phase=NAME", "Phase to explain") { |value| @phase = value }
      parser.on("--item=KEY", "Item key or display name to explain") { |value| @item = value }
    end

    def run(arguments : Array(String)) : ExitCode
      subject = parse(arguments).first?

      phase = @phase.presence
      item = @item.presence
      # Each is one question; two at once would be two, and none is none.
      unless [subject, phase, item].count { |value| !value.nil? } == 1
        raise Failure.invalid_input(
          "Say what to explain: a kind or topic (fluxion explain pacman-packages), " \
          "or one of --phase NAME or --item KEY for this profile. " \
          "Topics: #{KindReference::TOPICS.keys.join(", ")}")
      end

      return explain_subject(subject) if subject
      phase ? explain_phase(phase) : explain_item(item.not_nil!)
    end

    # The schema reference for a kind or a part of the profile. Needs no
    # profile: the answer is a property of the build, like `kinds`.
    private def explain_subject(subject : String) : ExitCode
      name = subject.strip.downcase
      reference = KindReference.for(name)
      unless reference
        hint = Levenshtein.find(name, KindReference.subjects).try { |match| " Did you mean '#{match}'?" }
        raise Failure.invalid_input(
          "Nothing to explain under '#{subject}'.#{hint} Kinds: fluxion kinds. " \
          "Topics: #{KindReference::TOPICS.keys.join(", ")}")
      end

      if @format.json?
        puts({"subject" => name, "reference" => reference}.to_json)
      else
        puts reference
      end
      ExitCode::Success
    end

    private def explain_phase(name : String) : ExitCode
      profile = load_profile
      phase = profile.phase?(name)
      unless phase
        raise Failure.invalid_input(
          "Unknown phase '#{name}'. Valid phases: #{profile.phases.map(&.name).join(", ")}")
      end

      if @format.json?
        puts({
          "kind"                => "phase",
          "name"                => phase.name,
          "dependsOn"           => phase.depends_on,
          "restartEffect"       => phase.restart_policy.json_name,
          "continueOnStepError" => phase.continue_on_step_error?,
          "steps"               => phase.steps.map { |step| {"name" => step.name, "type" => step.kind, "items" => step.items.size} },
        }.to_json)
        return ExitCode::Success
      end

      puts "#{Style.bold("Phase:")} #{Style.bold(phase.name)}"
      puts "#{Style.dim("Depends on:")}   #{phase.depends_on.empty? ? "(none)" : phase.depends_on.join(", ")}"
      puts "#{Style.dim("Restart:")}      #{phase.restart_policy}"
      puts "#{Style.dim("On failure:")}   #{phase.continue_on_step_error? ? "continue" : "stop and block dependents"}"
      puts
      puts Style.bold("Steps:")
      phase.steps.each do |step|
        puts "  #{Style.cyan(step.name)} #{Style.dim("(#{step.kind})")} — #{step.summary}"
      end
      ExitCode::Success
    end

    private def explain_item(key : String) : ExitCode
      report = build_report
      # Matching on either the key or the display name is what lets a user
      # paste whichever one the previous command printed.
      entry = report.entries.find { |candidate| candidate.key == key || candidate.display == key }
      unless entry
        raise Failure.invalid_input("Unknown item '#{key}'")
      end

      profile = report.profile
      phase = profile.phases.find { |candidate| candidate.steps.any?(&.name.== entry.step) }
      # JSON keeps `phase` null when there is no phase: a null is a value a
      # program can test, whereas a parenthesised label is prose.
      if @format.json?
        puts(entry_json(entry).merge({"phase" => phase.try(&.name)}).to_json)
        return ExitCode::Success
      end

      # A source setup belongs to no phase — it runs before all of them — so
      # the text view names where the item came from rather than calling it
      # "(unknown)".
      origin = phase.try(&.name) ||
               (profile.source_setups.any?(&.name.== entry.step) ? "(source setup)" : "(unknown)")

      puts "#{Style.bold("Item:")} #{Style.bold(entry.display)}"
      puts "#{Style.dim("Phase:")}  #{origin}"
      puts "#{Style.dim("Step:")}   #{entry.step}"
      puts "#{Style.dim("Type:")}   #{entry.type}"
      puts "#{Style.dim("Status:")} #{colour_for(entry.classification, entry.classification.label)}"
      puts "#{Style.dim("Reason:")} #{entry.detail}"
      ExitCode::Success
    end
  end
end
