module Fluxion::Config
  # Shell-driven kinds and the two human-checkpoint kinds.
  module StepParser
    # A typed interpreter. `shell-scripts` accepts only the three bare names —
    # an absolute path belongs to `commands`, which takes an argv rather than
    # handing a file to an interpreter Fluxion cannot reason about.
    private def script_shell(context : Context, node : Node) : ShellKind?
      raw = context.optional_string(node)
      return unless raw

      if raw.includes?('/')
        context.error(node.path, "must be a bare shell name, not a path",
          "one of #{ShellKind.values.map(&.config_name).join(", ")}; use kind: commands with argv for anything else")
        return
      end

      shell = ShellKind.from_config?(raw)
      return shell if shell

      context.error(node.path, "unsupported shell '#{raw}'",
        "one of #{ShellKind.values.map(&.config_name).join(", ")}")
      nil
    end

    private def shell_script(context : Context, node : Node, name : String, description : String?, probe : String?) : Step?
      working_dir = context.local_path(node["workingDir"], required: false)
      step_shell = script_shell(context, node["shell"])
      scripts_node = node["scripts"]

      items = if scripts_node.present?
                reject_item_fields_beside_scripts(context, node)
                scripts_node.items.map_with_index do |entry, index|
                  shell_script_item(context, entry, "#{name}[#{index}]", working_dir, step_shell)
                end.compact
              else
                # A single script may be declared inline on the step instead.
                item = shell_script_item(context, node, name, working_dir, step_shell)
                item ? [item] : [] of ShellScriptItem
              end

      if items.empty?
        context.error(scripts_node.present? ? scripts_node.path : node.path, "script items must not be empty")
        return
      end
      report_duplicates(context, node.path, items.map(&.name), "script item name")
      items = context.select_items(items, "shell-scripts")
      # Every item was for some other host. That is a step with nothing to do
      # here, already listed item by item as skipped — not an empty step.
      return if items.empty?

      ShellScriptStep.new(
        name, items, working_dir,
        shell: step_shell,
        description: description,
        continue_on_error: context.bool(node["continueOnError"], false),
        probe_command: probe,
        exports: exports(context, node["exports"]),
      )
    end

    # What the spec holds for its items whichever way they are written.
    SCRIPT_STEP_DEFAULTS = %w[shell workingDir]

    # The spec takes every item field so that one script can be written on it
    # directly. Beside a `scripts` list nothing reads them: a `when` there
    # guarded nothing, `sudo` ran nothing as root and `confirm` asked for
    # nothing, while the profile validated. Each is named instead.
    private def reject_item_fields_beside_scripts(context : Context, node : Node) : Nil
      node.keys.each do |key|
        next unless Schema::SCRIPT_ITEM[key]
        next if SCRIPT_STEP_DEFAULTS.includes?(key)

        hint = if key == "when"
                 "to guard every script, write when on the step, beside kind; to guard one, on its item"
               else
                 "write it on each item under scripts, which is where it is read"
               end
        context.error(node[key].path, "applies to a single script written on the spec, and this spec lists scripts", hint)
      end
    end

    private def shell_script_item(context : Context, node : Node, fallback_name : String,
                                  inherited_dir : String?, step_shell : ShellKind? = nil) : ShellScriptItem?
      # A bare string in the `scripts` list is just a path.
      if node.scalar?
        path = node.string?
        return unless path
        return ShellScriptItem.new(name: path, script: context.resolve_local(path), working_dir: inherited_dir)
      end

      script_node = node["script"]
      url_node = node["url"]
      content_node = node["content"]
      has_script = script_node.present?
      has_url = url_node.present?
      has_content = content_node.present?

      return unless valid_script_source?(context, node, content_node, has_script, has_url, has_content)

      shell = script_shell(context, node["shell"])
      return unless valid_inline_shell?(context, node, has_content, shell, step_shell)

      sha256 = context.sha256(node["sha256"])
      return unless valid_script_digest?(context, node, has_url, sha256)

      url = has_url ? context.https_url(url_node) : nil
      return if has_url && url.nil?

      # Resolved before the shared block below because a missing path reports
      # its own error, and the splat has to come first in the argument list.
      script = has_script ? context.local_path(script_node) : nil

      ShellScriptItem.new(
        **shell_item_fields(context, node, inherited_dir),
        name: context.optional_string(node["name"]) || fallback_name,
        script: script,
        url: url,
        content: has_content ? content_node.string? : nil,
        shell: shell,
        args: node["args"].string_list,
        sha256: sha256,
      )
    end

    # A script item names its body exactly once: a local path, a remote URL, or
    # an inline block. Two of them is ambiguous and none of them is empty, and
    # either way there is nothing to run.
    private def valid_script_source?(context : Context, node : Node, content_node : Node,
                                     has_script : Bool, has_url : Bool, has_content : Bool) : Bool
      if has_content && content_node.string?.nil?
        context.error(content_node.path, "must be a string",
          "a script body, usually written as a YAML block with |")
        return false
      end

      unless [has_script, has_url, has_content].count(true) == 1
        context.error(node.path, "must define exactly one of script, url or content")
        return false
      end

      true
    end

    # An inline body has no shebang to read and no file to open, so the
    # interpreter cannot be inferred and must be stated. The step's `shell:` is
    # a default for its items, so it satisfies that requirement just as an
    # item-level one does.
    private def valid_inline_shell?(context : Context, node : Node, has_content : Bool,
                                    shell : ShellKind?, step_shell : ShellKind?) : Bool
      return true unless has_content && shell.nil? && step_shell.nil?
      context.error(node["shell"].path,
        "is required for an inline content script",
        "one of #{ShellKind.values.map(&.config_name).join(", ")}; there is no shebang to read")
      false
    end

    # A remote script must be pinned to a digest, and only a remote script may
    # carry one.
    private def valid_script_digest?(context : Context, node : Node,
                                     has_url : Bool, sha256 : Checksum?) : Bool
      if has_url && sha256.nil?
        context.error(node["sha256"].path,
          "is required for a remote script",
          "Fluxion verifies the digest before executing, including under sudo")
        return false
      end

      # A warning shaped as an error, and deliberately not fatal: a stray
      # digest on a local script is a mistake worth naming, but it does not
      # make the item unrunnable, so parsing continues.
      if !has_url && node["sha256"].present?
        context.error(node["sha256"].path, "is only valid for a remote URL",
          "a local script is an operator-controlled input, and an inline body is already in the profile")
      end

      true
    end

    private def shell_command(context : Context, node : Node, name : String, description : String?, probe : String?) : Step?
      shell = context.optional_string(node["shell"]) || ShellCommandStep::DEFAULT_SHELL
      working_dir = context.local_path(node["workingDir"], required: false)
      commands_node = node["commands"]

      items = commands_node.items.map_with_index do |entry, index|
        shell_command_item(context, entry, "#{name}[#{index}]", shell, working_dir)
      end.compact

      if items.empty?
        # Only when none was written: an item that was refused has said why.
        context.error(commands_node.path, "commands must not be empty") if commands_node.items.empty?
        return
      end
      report_duplicates(context, commands_node.path, items.map(&.name), "command item name")
      items = context.select_items(items, "commands")
      # See `shell_script`: all items guarded away is not an error.
      return if items.empty?

      ShellCommandStep.new(
        name, items, shell, working_dir,
        description: description,
        continue_on_error: context.bool(node["continueOnError"], true),
        probe_command: probe,
        exports: exports(context, node["exports"]),
      )
    end

    # `exports:` — what the step leaves in the environment of the steps after
    # it. See `Executor::RunEnvironment`.
    private def exports(context : Context, node : Node) : StepExports
      return StepExports.none unless node.present?
      unless node.mapping?
        context.error(node.path, "exports must be an object", "with any of path, env and source")
        return StepExports.none
      end

      variables = environment(context, node["env"]).to_h { |variable| {variable.name, variable.value} }
      StepExports.new(
        path: exported_paths(context, node["path"]),
        variables: variables,
        files: exported_paths(context, node["source"]),
      )
    end

    # Absolute once `~` is expanded: a relative PATH entry means a different
    # directory to every command that changes directory, which is never what
    # an installer's bin directory is.
    private def exported_paths(context : Context, node : Node) : Array(String)
      paths = [] of String
      # One path may be written without the list, as in every other field
      # that takes a list of strings.
      (node.scalar? ? [node] : node.items).each do |entry|
        path = entry.string?.try { |raw| context.expand_home(raw.strip) }
        if path.nil? || !path.starts_with?('/')
          context.error(entry.path, "must be an absolute path", "~ and ${HOME} are expanded")
          next
        end
        paths << Path.posix(path).normalize.to_s
      end
      paths
    end

    private def shell_command_item(context : Context, node : Node, fallback_name : String, shell : String, inherited_dir : String?) : ShellCommandItem?
      # A bare string runs through the shell; a bare array is a direct argv
      # vector. Keeping them distinct all the way down is what lets previews
      # and redaction reflect the real execution boundary.
      if node.scalar?
        command = node.string?
        return unless command
        return ShellCommandItem.new(name: command, shell_command: command, shell: shell, working_dir: inherited_dir)
      end

      if node.sequence?
        argv = argument_vector(context, node)
        return if argv.nil? || argv.empty?
        return ShellCommandItem.new(name: argv.join(' '), argv: argv, shell: shell, working_dir: inherited_dir)
      end

      return unless one_command_spelling?(context, node)

      run_node = node["run"]
      shell_command = context.optional_string(node["shellCommand"]) ||
                      (run_node.scalar? ? run_node.string? : nil)

      argv = if node["argv"].present?
               # The field check has already named a null in this one.
               node["argv"].string_list
             elsif run_node.sequence?
               # Nil when an element was refused, which has been said.
               argument_vector(context, run_node) || return
             elsif node["command"].present?
               [context.require_string(node["command"], "command")] + node["args"].string_list
             end

      if (shell_command.nil?) == (argv.nil? || argv.empty?)
        context.error(node.path, "must define exactly one shell string or direct argv command")
        return
      end

      ShellCommandItem.new(
        **shell_item_fields(context, node, inherited_dir),
        name: context.optional_string(node["name"]) || shell_command || fallback_name,
        shell_command: shell_command,
        argv: argv,
        shell: context.optional_string(node["shell"]) || shell,
      )
    end

    # The ways an item can say what to run. `run` is two of them — a string
    # for the shell, a list for an argv — and counts once either way.
    COMMAND_SPELLINGS = %w[shellCommand run argv command]

    # Two spellings on one item used to validate, and the second was dropped:
    # `{argv: [...], command: x}` ran the argv. `args` belongs to `command`
    # alone, and beside any other spelling it was read by nothing, so
    # `{argv: [pacman, -S], args: [git]}` installed no package.
    private def one_command_spelling?(context : Context, node : Node) : Bool
      written = COMMAND_SPELLINGS.select { |key| node[key].present? }
      if written.size > 1
        context.error(node.path, "says what to run #{written.size} times: #{written.join(", ")}",
          "keep one of them")
        return false
      end

      if node["args"].present? && written.first? != "command"
        context.error(node["args"].path, "is only read beside command",
          written.empty? ? "name the program with command" : "append the arguments to #{written.first}")
        return false
      end
      true
    end

    # A direct argv, element for element. A YAML null in one (`~`, `null`, an
    # empty entry) used to be left out, so `[ls, -la, ~]` listed the working
    # directory; nothing but a string can be an argument.
    private def argument_vector(context : Context, node : Node) : Array(String)?
      valid = true
      node.each_item do |element|
        next if element.scalar?
        valid = false
        hint = element.null? ? "an unquoted ~ or null is YAML for nothing; quote it, or write ${HOME}" : nil
        context.error(element.path, "must be a string", hint)
      end
      node.string_list if valid
    end

    # The option block both structured item kinds share, read once here the way
    # `ShellItemFields` names it in the domain. Splatted into both constructors
    # so adding or re-defaulting a shared option is one edit rather than two
    # lists a hundred lines apart that nothing checks against each other.
    private def shell_item_fields(context : Context, node : Node, inherited_dir : String?)
      {
        working_dir:        context.local_path(node["cwd", "workingDir"], required: false) || inherited_dir,
        environment:        environment(context, node["env"]),
        sudo:               context.bool(node["sudo"], false),
        allowed_exit_codes: exit_codes(context, node["allowedExitCodes"]),
        creates:            context.local_path(node["creates"], required: false),
        unless_command:     context.optional_string(node["unless"]),
        confirm:            confirm(context, node["confirm"]),
        timeout:            item_timeout(context, node),
        condition:          ConditionParser.parse(context, node["when"]),
      }
    end

    private def item_timeout(context : Context, node : Node) : Time::Span
      seconds = node["timeoutSeconds"].int?
      if seconds
        if seconds <= 0
          context.error(node["timeoutSeconds"].path, "must be a positive integer")
          return ShellItemFields::DEFAULT_TIMEOUT
        end
        return seconds.seconds
      end
      context.duration(node["timeout"], ShellItemFields::DEFAULT_TIMEOUT)
    end

    private def exit_codes(context : Context, node : Node) : Array(Int32)
      return [] of Int32 unless node.present?
      codes = [] of Int32
      node.each_item do |entry|
        value = entry.int?
        if value.nil? || value < 0
          context.error(entry.path, "allowedExitCodes must contain non-negative integers")
          next
        end
        codes << value
      end
      codes
    end

    # `confirm: true` is shorthand for a generic prompt; a string supplies its
    # own wording; `confirm: false` asks for nothing. A prompt is stored, so
    # nil means "do not ask" and anything else means the item needs
    # `apply --yes`.
    #
    # The flag is asked first. `string?` renders a boolean as "true"/"false",
    # so asking it first made `confirm: false` a non-nil prompt reading
    # "false" — turning confirmation ON for an item that explicitly turned it
    # off. And it is asked with `bool?`, which also reads `yes`, `no`, `on`
    # and `off`: the profile parser keeps those as the words that were written
    # (see `Document`), and `confirm: no` has to go on meaning no. The price is
    # that a prompt cannot consist of one of those words alone.
    private def confirm(context : Context, node : Node) : String?
      return unless node.present?

      case node.bool?
      when true  then return "confirm"
      when false then return
      end

      if value = node.string?
        return value unless value.strip.empty?
      end

      context.error(node.path, "must be a boolean or non-blank string")
      nil
    end

    private def environment(context : Context, node : Node) : Array(ShellEnvironmentVariable)
      return [] of ShellEnvironmentVariable unless node.present?
      unless node.mapping?
        context.error(node.path, "env must be an object")
        return [] of ShellEnvironmentVariable
      end

      variables = [] of ShellEnvironmentVariable
      node.each_entry do |name, value|
        unless ShellEnvironmentVariable.portable_name?(name)
          context.error(value.path, "environment variable name must be portable",
            "letters, digits and underscore, not starting with a digit")
          next
        end

        if value.scalar?
          text = value.string?
          if text.nil?
            context.error(value.path, "value must be a string")
            next
          end
          variables << ShellEnvironmentVariable.new(name, text, ShellEnvironmentVariable.sensitive_name?(name))
          next
        end

        unless value.mapping?
          context.error(value.path, "must be a string or object")
          next
        end

        text = value["value"].string?
        if text.nil?
          context.error(value["value"].path, "value is required and must be a string")
          next
        end
        sensitive = value["sensitive"].bool?
        if value["sensitive"].present? && sensitive.nil?
          context.error(value["sensitive"].path, "must be a boolean")
        end
        variables << ShellEnvironmentVariable.new(name, text,
          sensitive.nil? ? ShellEnvironmentVariable.sensitive_name?(name) : sensitive)
      end
      variables
    end

    private def shell_reload(context : Context, node : Node, name : String, description : String?) : Step?
      ShellReloadStep.new(name, context.optional_enum(node["shell"], "shell", ShellKind::Zsh), description)
    end

    private def default_shell(context : Context, node : Node, name : String, description : String?, probe : String?) : Step?
      path = context.absolute_path(node["shell", "shellPath"])
      return unless path
      DefaultShellStep.new(name, path, description, probe)
    end

    private def assert_step(context : Context, node : Node, name : String, description : String?) : Step?
      command = context.require_string(node["command"], "assert command")
      return if command.empty?

      # A default message is better than none, but a profile that supplies one
      # is telling the user how to fix the machine, which is the whole point.
      message = context.optional_string(node["message"]) || "Assertion failed: #{name}"

      AssertStep.new(
        name, command, message,
        shell: context.optional_string(node["shell"]) || AssertStep::DEFAULT_SHELL,
        working_dir: context.local_path(node["workingDir"], required: false),
        description: description,
      )
    end

    private def manual(context : Context, node : Node, name : String, description : String?, probe : String?) : Step?
      message = context.require_string(node["message"], "manual message")
      return if message.empty?
      if probe.nil?
        context.warning(node.path,
          "manual steps without a probeCommand can never be marked complete",
          "add a probeCommand so a rerun can skip it")
      end
      ManualStep.new(name, message, description, probe)
    end
  end
end
