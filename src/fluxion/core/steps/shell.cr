module Fluxion
  # An environment variable handed to a script or command.
  #
  # `sensitive` drives redaction: the value is masked in previews, live output,
  # failure text, and state fingerprints. It is inferred from the name when the
  # profile does not say, so `GITHUB_TOKEN` is protected without being asked.
  struct ShellEnvironmentVariable
    PORTABLE_NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/

    # Names that almost always carry a secret. Getting this wrong in the safe
    # direction only costs a `<redacted>` in the output; getting it wrong the
    # other way leaks a token into logs and state. The list lives here rather
    # than beside either of its users so the parser's inference and the output
    # scrubber cannot disagree about what counts as a secret.
    #
    # Kept as a String because `Executor::Redaction` interpolates it into its
    # own `name=value` and `--flag value` patterns, where the surrounding
    # context differs from the one below.
    SENSITIVE_NAME_FRAGMENT = "(?:api[._-]?key|access[._-]?key|private[._-]?key|" \
                              "key[._-]?passphrase|passphrase|authorization|token|" \
                              "secret|password|passwd|credentials?)"

    SENSITIVE_NAME = /(^|[^a-z0-9])#{SENSITIVE_NAME_FRAGMENT}($|[^a-z0-9])/

    # Hoisted out of `sensitive_name?` because a regex literal with
    # interpolation is rebuilt — and so recompiled by PCRE2 — on every
    # evaluation, which measured 28x the cost of matching against a constant.
    # `sensitive_name?` runs once per argv element, so that recompilation was
    # dominating the check it exists to perform.
    private CAMEL_BOUNDARY = /([a-z0-9])([A-Z])/

    getter name : String
    getter value : String
    getter? sensitive : Bool

    def initialize(@name : String, @value : String, @sensitive : Bool = false)
    end

    def self.portable_name?(name : String) : Bool
      name.matches?(PORTABLE_NAME)
    end

    # True when a name suggests its value is a secret. Splits camelCase first
    # so `githubToken` is caught as well as `GITHUB_TOKEN`.
    def self.sensitive_name?(name : String) : Bool
      name.gsub(CAMEL_BOUNDARY, "\\1_\\2").downcase.matches?(SENSITIVE_NAME)
    end
  end

  # Fields shared by the two structured item kinds. Both support the same
  # idempotency guards and execution controls; only the thing being run differs.
  module ShellItemFields
    DEFAULT_TIMEOUT = 30.minutes

    getter name : String
    getter working_dir : String?
    getter environment : Array(ShellEnvironmentVariable)
    getter? sudo : Bool

    # Exit codes treated as success. An empty list means `[0]` — a profile that
    # writes `allowedExitCodes: []` means "the default", not "nothing succeeds".
    getter allowed_exit_codes : Array(Int32)

    # Skip when this path already exists.
    getter creates : String?

    # Skip when this shell snippet exits 0.
    getter unless_command : String?

    # Requires `apply --yes`. Fluxion never prompts interactively for these,
    # in either plain or TUI mode.
    getter confirm : String?

    getter timeout : Time::Span
    getter condition : Condition?

    def allows_exit_code?(code : Int32) : Bool
      @allowed_exit_codes.includes?(code)
    end

    def confirmation_required? : Bool
      !@confirm.nil?
    end

    # An empty `allowedExitCodes` means "only zero", not "any code". Both
    # including structs normalise through this in their constructor rather than
    # repeating the conditional.
    protected def self.normalize_exit_codes(codes : Array(Int32)) : Array(Int32)
      codes.empty? ? [0] : codes
    end

    # How a variable counts towards an item's digest. A secret counts by
    # name only: a rotated token is not a reason to run a one-off again, and
    # its value belongs in no file, hashed or not.
    def self.environment_input(variable : ShellEnvironmentVariable) : String
      variable.sensitive? ? "env=#{variable.name}" : "env=#{variable.name}=#{variable.value}"
    end
  end

  # One script inside a `shell-script` step.
  #
  # Exactly one of three sources: `script`, an operator-controlled local file;
  # `url`, a remote artifact that must be pinned by `sha256`; or `content`, a
  # body written inline in the profile. The asymmetry is deliberate — a local
  # path and an inline body are already inside the trust boundary, a URL is
  # not, which is why only the URL carries a digest.
  struct ShellScriptItem
    include ShellItemFields

    getter script : String?
    getter url : String?

    # An inline script body, written into the run's private workspace and
    # executed from there. The third and last source: exactly one of `script`,
    # `url` or `content`.
    getter content : String?

    getter args : Array(String)
    getter sha256 : Checksum?

    # The interpreter this item asked for, if it did. Nil means fall back to
    # the step's, then to the file's shebang, then to bash.
    getter shell : ShellKind?

    def initialize(
      @name : String,
      @script : String? = nil,
      @url : String? = nil,
      @content : String? = nil,
      @shell : ShellKind? = nil,
      @args : Array(String) = [] of String,
      @working_dir : String? = nil,
      @environment : Array(ShellEnvironmentVariable) = [] of ShellEnvironmentVariable,
      @sudo : Bool = false,
      allowed_exit_codes : Array(Int32) = [] of Int32,
      @creates : String? = nil,
      @unless_command : String? = nil,
      @confirm : String? = nil,
      @timeout : Time::Span = ShellItemFields::DEFAULT_TIMEOUT,
      @sha256 : Checksum? = nil,
      @condition : Condition? = nil,
    )
      @allowed_exit_codes = ShellItemFields.normalize_exit_codes(allowed_exit_codes)
    end

    def remote? : Bool
      !@url.nil?
    end

    def inline? : Bool
      !@content.nil?
    end

    # Human-facing label for where the script comes from, used as the item's
    # `display`: the local path for `script:`, the item name for an inline
    # `content:` body, or the URL with credentials and query parameters
    # stripped for `url:`. This is not the item key — that is `name`, which is
    # what `ShellScriptExecutor#find` and `requires_approval?` match on and
    # what state and plans record.
    def source_label : String
      script = @script
      return script if script

      return @name if @content

      PublicUrl.from(@url || @name)
    end
  end

  # One command inside a `shell-command` step.
  #
  # A shell string and a direct argv vector stay distinct all the way through:
  # previews, redaction, and the execution boundary all need to know which one
  # they are looking at, because only one of them involves a shell parser.
  struct ShellCommandItem
    include ShellItemFields

    getter shell_command : String?
    getter argv : Array(String)?
    getter shell : String

    def initialize(
      @name : String,
      @shell_command : String? = nil,
      @argv : Array(String)? = nil,
      @shell : String = "/bin/bash",
      @working_dir : String? = nil,
      @environment : Array(ShellEnvironmentVariable) = [] of ShellEnvironmentVariable,
      @sudo : Bool = false,
      allowed_exit_codes : Array(Int32) = [] of Int32,
      @creates : String? = nil,
      @unless_command : String? = nil,
      @confirm : String? = nil,
      @timeout : Time::Span = ShellItemFields::DEFAULT_TIMEOUT,
      @condition : Condition? = nil,
    )
      @allowed_exit_codes = ShellItemFields.normalize_exit_codes(allowed_exit_codes)
    end

    # A convenience for the common case, where every command is a bare shell
    # string and the item name is the command itself.
    def self.shell(command : String, shell : String = "/bin/bash", working_dir : String? = nil) : self
      new(name: command, shell_command: command, shell: shell, working_dir: working_dir)
    end

    def direct? : Bool
      !@argv.nil?
    end

    def command : Array(String)
      argv = @argv
      base = argv ? argv.dup : [@shell, "-lc", @shell_command.not_nil!]
      @sudo ? ["sudo"] + base : base
    end
  end

  # `type: shell-script` — run local or HTTPS-fetched shell scripts.
  class ShellScriptStep < Step
    include ExportsEnvironment

    # Named `scripts`, not `items`, and matching `ShellCommandStep#commands`:
    # `Step#items` is the `ItemRef` view, and an `items` getter here would be
    # shadowed by that override.
    getter scripts : Array(ShellScriptItem)
    getter working_dir : String?

    # The interpreter every item in this step uses unless it names its own.
    getter shell : ShellKind?

    getter exports : StepExports

    def initialize(
      name : String,
      @scripts : Array(ShellScriptItem),
      @working_dir : String? = nil,
      @shell : ShellKind? = nil,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
      @exports : StepExports = StepExports.none,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "shell-script"
    end

    def item_type : ItemType
      ItemType::ShellScript
    end

    def items : Array(ItemRef)
      @scripts.map { |script| item(script.name, "script", script.source_label) }
    end

    def requires_approval?(item_key : String) : Bool
      @scripts.any? { |script| script.name == item_key && script.confirmation_required? }
    end

    # Which interpreter runs `item`, ignoring the shebang.
    #
    # Precedence is item, then step. The shebang is consulted only by the
    # executor and only for a local `script:` — the one source whose bytes
    # exist when the preview is built, so that `plan` and `apply` cannot name
    # different interpreters.
    def shell_for(item : ShellScriptItem) : ShellKind?
      item.shell || @shell
    end

    # Stands in for a local script that is not on disk, framed so that no
    # file's digest can produce it.
    MISSING_SCRIPT = "script=\0missing"

    # What decides the work is in no item key: an inline body, a remote
    # `sha256` pin, the bytes of a local file, and how each is run. Every
    # script's inputs, so that editing any of them changes the phase
    # fingerprint.
    def content_digest : String?
      Step.digest_of(@scripts.flat_map { |script| inputs_of(script) })
    end

    # One script's own inputs: editing the second script of a step runs the
    # second script again, not the one-off beside it.
    def item_digest(key : String) : String?
      @scripts.find { |script| script.name == key }.try { |script| Step.digest_of(inputs_of(script)) }
    end

    # Bodies and pins only, as state recorded them before local files,
    # arguments, environment and privilege counted.
    def former_digest : String?
      Step.digest_of(@scripts.compact_map { |script| source_input(script) })
    end

    private def source_input(script : ShellScriptItem) : String?
      digest = script.sha256
      script.content.try { |body| "content=#{body}" } || digest.try { |sha| "sha256=#{sha.value}" }
    end

    # A local `script:` is hashed by its bytes, like a delegated tool's
    # config: it is the most common thing a migrated bootstrap repository
    # consists of, and "I edited the script and apply said unchanged" is the
    # failure this is here to prevent. Arguments, environment and privilege
    # are part of what running it means, so they count as well.
    private def inputs_of(script : ShellScriptItem) : Array(String)
      inputs = [] of String
      source = source_input(script) || script.script.try { |path| file_input(path) }
      inputs << source if source
      script.args.each { |argument| inputs << "arg=#{argument}" }
      script.environment.each { |variable| inputs << ShellItemFields.environment_input(variable) }
      inputs << "sudo=true" if script.sudo?
      inputs
    end

    private def file_input(path : String) : String
      return MISSING_SCRIPT unless File.file?(path)
      "script=#{Digest::SHA256.new.file(path).hexfinal}"
    rescue File::Error | IO::Error
      MISSING_SCRIPT
    end

    def summary : String
      Text.pluralize(@scripts.size, "script")
    end
  end

  # `type: shell-command` — run inline shell commands or direct argv vectors.
  class ShellCommandStep < Step
    include ExportsEnvironment

    DEFAULT_SHELL = "/bin/bash"

    getter commands : Array(ShellCommandItem)
    getter shell : String
    getter working_dir : String?
    getter exports : StepExports

    def initialize(
      name : String,
      @commands : Array(ShellCommandItem),
      @shell : String = DEFAULT_SHELL,
      @working_dir : String? = nil,
      description : String? = nil,
      continue_on_error : Bool = false,
      probe_command : String? = nil,
      @exports : StepExports = StepExports.none,
    )
      super(name, description, continue_on_error, probe_command)
    end

    def kind : String
      "shell-command"
    end

    def item_type : ItemType
      ItemType::ShellCommand
    end

    def items : Array(ItemRef)
      @commands.map { |command| item(command.name, "command") }
    end

    # An item key here is the command's `name`, which is the command itself
    # only when the profile wrote the item as a bare string or a bare array.
    # An item that carries its own `name:`, and a mapping item that gives
    # `argv:` without a name (the parser then names it `step[index]`), hide
    # what they run from the fingerprint — so editing the command behind a
    # stable name left a completed phase looking unchanged and it was skipped
    # without running anything. This is the same hole
    # `ShellScriptStep#content_digest` closes for inline bodies.
    #
    # A shell string whose name already *is* that string contributes nothing:
    # it is in the item key already, and hashing it a second time would give
    # every bare-string profile — which is nearly all of them — a digest where
    # it used to have none, invalidating completed phases for no gain.
    #
    # An argv vector always contributes, even when the auto-generated name
    # matches, because the key holds only the joined *text* and the text loses
    # what the vector said. `["echo", "hello world"]` and
    # `["echo hello", "world"]` are both named "echo hello world", and a bare
    # string rewritten as the equivalent array crosses the shell/direct-exec
    # boundary this file's header calls load-bearing while the name does not
    # move. Each element is inspected so the boundaries between them survive
    # the join.
    #
    # The environment and privilege a command declares are part of what
    # running it means, and count the same way; a command with neither
    # digests exactly as it did before they counted.
    def content_digest : String?
      Step.digest_of(@commands.flat_map { |command| inputs_of(command) })
    end

    # One command's own inputs: editing the command behind one name runs that
    # command again, not every one-off recorded beside it.
    def item_digest(key : String) : String?
      @commands.find { |command| command.name == key }.try { |command| Step.digest_of(inputs_of(command)) }
    end

    # What was run only, as state recorded it before environment and
    # privilege counted.
    def former_digest : String?
      Step.digest_of(@commands.compact_map { |command| executed_input(command) })
    end

    private def executed_input(command : ShellCommandItem) : String?
      if argv = command.argv
        return "argv=#{argv.map(&.inspect).join(' ')}"
      end

      executed = command.shell_command
      return if executed.nil? || executed == command.name
      "command=#{executed}"
    end

    private def inputs_of(command : ShellCommandItem) : Array(String)
      inputs = [] of String
      executed_input(command).try { |executed| inputs << executed }
      command.environment.each { |variable| inputs << ShellItemFields.environment_input(variable) }
      inputs << "sudo=true" if command.sudo?
      inputs
    end

    def requires_approval?(item_key : String) : Bool
      @commands.any? { |command| command.name == item_key && command.confirmation_required? }
    end

    def summary : String
      Text.pluralize(@commands.size, "command")
    end
  end

  # `type: shell-reload` — force later work through a fresh login shell.
  #
  # Needed when an earlier step wrote into shell startup files that later
  # commands have to observe; the already-running shell will never see them.
  class ShellReloadStep < Step
    getter shell : ShellKind

    def initialize(
      name : String,
      @shell : ShellKind = ShellKind::Zsh,
      description : String? = nil,
    )
      super(name, description, false, nil)
    end

    def kind : String
      "shell-reload"
    end

    def item_type : ItemType
      ItemType::ShellReload
    end

    def items : Array(ItemRef)
      [item(@shell.command, "shell-reload", @name)]
    end

    def summary : String
      "reload #{@shell}"
    end

    # The command actually run. It reports success explicitly rather than just
    # exiting, so a shell whose rc file swallows errors still fails the step
    # when it cannot start.
    def reload_argv : Array(String)
      [@shell.command, "--login", "-i", "-c", "echo 'Shell environment OK'; exit 0"]
    end
  end

  # `type: default-shell` — change the user's login shell.
  class DefaultShellStep < Step
    getter shell_path : String

    def initialize(
      name : String,
      @shell_path : String,
      description : String? = nil,
      probe_command : String? = nil,
    )
      super(name, description, false, probe_command)
    end

    def kind : String
      "default-shell"
    end

    def item_type : ItemType
      ItemType::DefaultShell
    end

    def items : Array(ItemRef)
      [item(@shell_path, "default-shell", @name)]
    end

    def summary : String
      "login shell #{@shell_path}"
    end

    # Setting a login shell that does not exist locks the user out of their own
    # account, so the path is a precondition of the kind rather than a check
    # `doctor` invented for it.
    def required_executable : String?
      @shell_path
    end
  end

  # `type: assert` — require a host condition before continuing.
  #
  # Distinct from a `shell-command` with `continueOnError: false` because the
  # failure message is written for a human who has to go fix something, not
  # for a debugging session.
  class AssertStep < Step
    DEFAULT_SHELL = "/bin/bash"

    getter command : String
    getter message : String
    getter shell : String
    getter working_dir : String?

    def initialize(
      name : String,
      @command : String,
      @message : String,
      @shell : String = DEFAULT_SHELL,
      @working_dir : String? = nil,
      description : String? = nil,
    )
      super(name, description, false, nil)
    end

    def kind : String
      "assert"
    end

    def item_type : ItemType
      ItemType::Assert
    end

    def items : Array(ItemRef)
      [item(@name, "assert")]
    end

    def summary : String
      "assert #{@name}"
    end

    def mutating? : Bool
      false
    end

    def rechecked_every_run? : Bool
      true
    end

    def argv : Array(String)
      [@shell, "-lc", @command]
    end
  end

  # `type: manual` — model a human checkpoint.
  #
  # The probe is what makes this more than a printed reminder: when it passes,
  # the checkpoint is recorded in state and never asked for again.
  class ManualStep < Step
    getter message : String

    def initialize(
      name : String,
      @message : String,
      description : String? = nil,
      probe_command : String? = nil,
    )
      super(name, description, false, probe_command)
    end

    def kind : String
      "manual"
    end

    def item_type : ItemType
      ItemType::Manual
    end

    def items : Array(ItemRef)
      [item(@name, "manual")]
    end

    def summary : String
      "manual: #{@message}"
    end

    def mutating? : Bool
      false
    end
  end

  # `kind: interrupt` — write a resumable checkpoint and stop cleanly.
  class InterruptStep < Step
    DEFAULT_EXIT_CODE = 75

    enum ResumeMode
      # Record this entry as complete and resume at the next one.
      Next
      # Resume at this entry, so it runs again.
      Current

      def self.from_config?(value : String?) : self?
        return unless value
        case value.strip.downcase
        when "next"    then Next
        when "current" then Current
        end
      end

      def config_name : String
        to_s.downcase
      end

      def to_s(io : IO) : Nil
        io << config_name
      end
    end

    getter message : String
    getter instructions : Array(String)
    getter resume_from : ResumeMode
    getter exit_code : Int32

    def initialize(
      name : String,
      @message : String,
      @instructions : Array(String) = [] of String,
      @resume_from : ResumeMode = ResumeMode::Next,
      @exit_code : Int32 = DEFAULT_EXIT_CODE,
      description : String? = nil,
    )
      super(name, description, false, nil)
    end

    def kind : String
      "interrupt"
    end

    def item_type : ItemType
      ItemType::Interrupt
    end

    def items : Array(ItemRef)
      [item(@name, "interrupt")]
    end

    def summary : String
      "interrupt: #{@message}"
    end

    def mutating? : Bool
      false
    end

    def halts? : Bool
      true
    end
  end
end
