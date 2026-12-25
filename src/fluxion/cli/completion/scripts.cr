module Fluxion::CLI
  module Completion
    # Renders the command tree as a completion script for one shell.
    #
    # All three scripts work the same way: find the command words already on
    # the line (skipping flags and the values of the flags that take one as a
    # separate word), then offer that command's subcommands, flags and values.
    module Scripts
      extend self

      SHELLS = %w[bash zsh fish]

      def render(shell : String, root : Node) : String
        case shell
        when "bash" then bash(root)
        when "zsh"  then zsh(root)
        else             fish(root)
        end
      end

      # Flags whose value is a separate word (`-c FILE`), which must not be
      # mistaken for a command when walking the line.
      private def separate_value_flags(root : Node) : Array(String)
        root.paths.flat_map { |(_, node)| node.flags.select(&.takes_value?).flat_map(&.names) }.uniq!.sort!
      end

      private def single_quoted(text : String) : String
        "'" + text.gsub("'", "'\\''") + "'"
      end

      # -- bash ---------------------------------------------------------------

      def bash(root : Node) : String
        String.build do |io|
          io << "# bash completion for fluxion. Load it with:\n"
          io << "#   source <(fluxion completion bash)\n"
          io << "_fluxion() {\n"
          io << "  local cur prev flag=\"\" path=\"\" word i\n"
          io << "  cur=\"${COMP_WORDS[COMP_CWORD]}\"\n"
          io << "  prev=\"${COMP_WORDS[COMP_CWORD-1]}\"\n"
          # readline splits `--format=json` into three words at the `=`.
          io << "  if [[ \"$cur\" == \"=\" ]]; then flag=\"$prev\"; cur=\"\"\n"
          io << "  elif [[ \"$prev\" == \"=\" ]]; then flag=\"${COMP_WORDS[COMP_CWORD-2]}\"\n"
          io << "  elif [[ \"$prev\" == -* ]]; then flag=\"$prev\"; fi\n"
          io << "  for ((i = 1; i < COMP_CWORD; i++)); do\n"
          io << "    word=\"${COMP_WORDS[i]}\"\n"
          io << "    case \"$word\" in\n"
          io << "      " << separate_value_flags(root).join('|') << ") [[ \"${COMP_WORDS[i+1]}\" == \"=\" ]] && ((i++)); ((i++)) ;;\n"
          io << "      -*|=) ;;\n"
          io << "      *) path=\"$path $word\" ;;\n"
          io << "    esac\n"
          io << "  done\n"
          io << "  path=\"${path# }\"\n"
          io << "  local subs=\"\" opts=\"\" values=\"\" files=\"\"\n"
          io << "  case \"$path\" in\n"
          root.paths.each { |(path, node)| bash_branch(io, path, node) }
          io << "  esac\n"
          io << "  if [[ -n \"$files\" ]]; then\n"
          io << "    COMPREPLY=($(compgen -f -- \"$cur\"))\n"
          io << "  elif [[ -n \"$values\" ]]; then\n"
          io << "    COMPREPLY=($(compgen -W \"$values\" -- \"$cur\"))\n"
          io << "  elif [[ \"$cur\" == -* ]]; then\n"
          io << "    COMPREPLY=($(compgen -W \"$opts\" -- \"$cur\"))\n"
          io << "  else\n"
          io << "    COMPREPLY=($(compgen -W \"$subs\" -- \"$cur\"))\n"
          io << "  fi\n"
          io << "}\n"
          io << "complete -o default -F _fluxion fluxion\n"
        end
      end

      private def bash_branch(io : IO, path : Array(String), node : Node) : Nil
        pattern = path.empty? ? "\"\"" : "\"#{path.join(' ')}\"*"
        words = node.children.map(&.name) + node.arguments
        io << "    " << pattern << ")\n"
        io << "      subs=\"" << words.join(' ') << "\"\n"
        io << "      opts=\"" << node.flags.flat_map(&.names).join(' ') << "\"\n"
        valued = node.flags.select { |flag| flag.path? || !flag.choices.empty? }
        unless valued.empty?
          io << "      case \"$flag\" in\n"
          valued.each do |flag|
            io << "        " << flag.names.join('|') << ") "
            io << (flag.path? ? "files=1" : "values=\"#{flag.choices.join(' ')}\"") << " ;;\n"
          end
          io << "      esac\n"
        end
        io << "      ;;\n"
      end

      # -- zsh ----------------------------------------------------------------

      def zsh(root : Node) : String
        String.build do |io|
          io << "#compdef fluxion\n"
          io << "# zsh completion for fluxion. Either save it on your fpath:\n"
          io << "#   fluxion completion zsh > ~/.zfunc/_fluxion   (with fpath+=~/.zfunc before compinit)\n"
          io << "# or load it from ~/.zshrc, after compinit:\n"
          io << "#   source <(fluxion completion zsh)\n"
          io << "_fluxion() {\n"
          io << "  local -a path_words flag_words subs\n"
          io << "  local word i\n"
          io << "  for (( i = 2; i < CURRENT; i++ )); do\n"
          io << "    word=${words[i]}\n"
          io << "    case $word in\n"
          io << "      " << separate_value_flags(root).join('|') << ") flag_words+=($word ${words[i+1]}); (( i++ )) ;;\n"
          io << "      -*) flag_words+=($word) ;;\n"
          io << "      *) path_words+=($word) ;;\n"
          io << "    esac\n"
          io << "  done\n"
          # `_arguments` reads the whole line, and would take the command
          # words for positional arguments and stop offering flags after
          # them. It is handed the line with those words taken out.
          io << "  words=(fluxion $flag_words \"${words[CURRENT]}\")\n"
          io << "  CURRENT=${#words}\n"
          io << "  case \"${(j: :)path_words}\" in\n"
          root.paths.each { |(path, node)| zsh_branch(io, path, node) }
          io << "  esac\n"
          io << "}\n"
          # Sourced rather than autoloaded: register it. Autoloaded from fpath,
          # the #compdef line above has already done so and this runs it.
          io << "if [[ \"${funcstack[1]}\" == \"_fluxion\" ]]; then\n"
          io << "  _fluxion \"$@\"\n"
          io << "elif (( $+functions[compdef] )); then\n"
          io << "  compdef _fluxion fluxion\n"
          io << "fi\n"
        end
      end

      private def zsh_branch(io : IO, path : Array(String), node : Node) : Nil
        pattern = path.empty? ? "\"\"" : "\"#{path.join(' ')}\"*"
        io << "    " << pattern << ")\n"
        unless node.children.empty?
          io << "      subs=(\n"
          node.children.each do |child|
            io << "        " << single_quoted("#{child.name}:#{child.summary.gsub(':', "\\:")}") << '\n'
          end
          io << "      )\n"
          io << "      [[ $PREFIX != -* ]] && _describe -t commands 'fluxion command' subs\n"
        end
        io << "      _arguments -s -S : \\\n"
        node.flags.each { |flag| io << "        " << zsh_spec(flag) << " \\\n" }
        io << "        " << zsh_positional(node) << '\n'
        io << "      ;;\n"
      end

      # The positional slot: the words it may hold, or a slot that offers
      # nothing. It has to be declared either way, or `_arguments` answers a
      # word that is not a flag with "no more arguments".
      private def zsh_positional(node : Node) : String
        single_quoted("*:argument:(#{node.arguments.join(' ')})")
      end

      private def zsh_spec(flag : Flag) : String
        description = flag.description.gsub('[', "\\[").gsub(']', "\\]").gsub(':', "\\:")
        action = if flag.path?
                   ":file:_files"
                 elsif !flag.choices.empty?
                   ":value:(#{flag.choices.join(' ')})"
                 elsif flag.takes_value?
                   ":value:"
                 else
                   ""
                 end

        forms = [] of String
        flag.short.try { |name| forms << "-#{name}#{flag.takes_value? ? "+" : ""}" }
        flag.long.try { |name| forms << "--#{name}#{flag.takes_value? ? "=" : ""}" }
        exclusion = flag.names.size > 1 ? "(#{flag.names.join(' ')})" : ""
        forms.map { |form| single_quoted("#{exclusion}#{form}[#{description}]#{action}") }.join(' ')
      end

      # -- fish ---------------------------------------------------------------

      def fish(root : Node) : String
        String.build do |io|
          io << "# fish completion for fluxion. Install it with:\n"
          io << "#   fluxion completion fish > ~/.config/fish/completions/fluxion.fish\n"
          # The words before the cursor that are neither flags nor the values
          # of the flags that take one as a separate word.
          io << "function __fluxion_path\n"
          io << "    set -l words (commandline -opc)\n"
          io << "    set -e words[1]\n"
          io << "    set -l skip 0\n"
          io << "    set -l found\n"
          io << "    for word in $words\n"
          io << "        if test $skip -eq 1\n"
          io << "            set skip 0\n"
          io << "            continue\n"
          io << "        end\n"
          io << "        switch $word\n"
          io << "            case " << separate_value_flags(root).join(' ') << "\n"
          io << "                set skip 1\n"
          io << "            case '-*'\n"
          io << "            case '*'\n"
          io << "                set -a found $word\n"
          io << "        end\n"
          io << "    end\n"
          io << "    string join ' ' -- $found\n"
          io << "end\n"
          io << "function __fluxion_at\n"
          io << "    set -l path (__fluxion_path)\n"
          io << "    test \"$path\" = \"$argv\"\n"
          io << "end\n"
          io << "function __fluxion_under\n"
          io << "    set -l path (__fluxion_path)\n"
          io << "    string match -q -- \"$argv*\" \"$path\"\n"
          io << "end\n"
          io << "complete -c fluxion -f\n"
          root.paths.reverse_each { |(path, node)| fish_node(io, path, node) }
        end
      end

      private def fish_node(io : IO, path : Array(String), node : Node) : Nil
        at = "-n #{single_quoted("__fluxion_at #{path.join(' ')}".strip)}"
        under = path.empty? ? "" : "-n #{single_quoted("__fluxion_under #{path.join(' ')}")} "

        node.children.each do |child|
          io << "complete -c fluxion " << at << " -a " << child.name << " -d " << single_quoted(child.summary) << '\n'
        end
        unless node.arguments.empty?
          io << "complete -c fluxion " << at << " -a " << single_quoted(node.arguments.join(' ')) << '\n'
        end

        # The root's flags are the global ones, which every command lists for
        # itself; emitting them here too would offer each of them twice.
        return if path.empty? && !node.children.empty?
        return unless node.children.empty?

        node.flags.each do |flag|
          io << "complete -c fluxion " << under
          flag.short.try { |name| io << "-s " << name << ' ' }
          flag.long.try { |name| io << "-l " << name << ' ' }
          if flag.path?
            io << "-r -F "
          elsif !flag.choices.empty?
            io << "-x -a " << single_quoted(flag.choices.join(' ')) << ' '
          elsif flag.takes_value?
            io << "-x "
          end
          io << "-d " << single_quoted(flag.description) << '\n'
        end
      end
    end
  end
end
