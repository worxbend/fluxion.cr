module Fluxion::Executor
  # What Fluxion asks of sudo. Abstract so the session logic can be specified
  # without a sudo to ask, and without a password to type.
  abstract class SudoAuthority
    abstract def installed? : Bool

    # Whether a privileged command would run right now without a password.
    abstract def ready? : Bool

    # Whether there is a terminal sudo could ask for a password on.
    abstract def terminal? : Bool

    # Whether `SUDO_ASKPASS` names a helper sudo could ask instead.
    abstract def askpass? : Bool

    # Both hand the conversation to sudo and report only whether it ended in
    # a valid credential.
    abstract def authenticate_on_terminal : Bool
    abstract def authenticate_with_askpass : Bool

    # Renews the credential without asking for anything.
    abstract def refresh : Bool

    # How long sudoers lets a credential live, when it says; nil for sudo's
    # default. Zero or less than zero are meaningful: never, and for ever.
    abstract def timestamp_timeout : Time::Span?
  end

  # The real sudo.
  #
  # Nothing here reads, holds or forwards a password. Authentication is sudo's
  # own conversation with the terminal (or with the askpass helper): Fluxion
  # starts it, steps aside, and looks at the exit status.
  class SystemSudo < SudoAuthority
    TIMESTAMP_TIMEOUT = /\btimestamp_timeout=(-?\d+(?:\.\d+)?)/

    def installed? : Bool
      Sudo.available?
    end

    # `sudo -n true` rather than `sudo -n -v`: with the default `verifypw all`
    # the latter wants a password as soon as one of the user's sudoers entries
    # does, even when the entry that would actually match is NOPASSWD.
    def ready? : Bool
      quiet("-n", "true")
    end

    def terminal? : Bool
      # sudo reads a password from the controlling terminal, whatever stdin
      # is, so that is the thing to ask about.
      File.open("/dev/tty", "r+", &.tty?)
    rescue IO::Error
      false
    end

    def askpass? : Bool
      helper = ENV["SUDO_ASKPASS"]?
      !helper.nil? && !helper.empty? && File::Info.executable?(helper)
    end

    def authenticate_on_terminal : Bool
      converse("-v")
    end

    def authenticate_with_askpass : Bool
      converse("-A", "-v")
    end

    def refresh : Bool
      quiet("-n", "-v") || ready?
    end

    # A sudoers source that is slow to answer — LDAP, SSSD — must not hold
    # the run up before its first step; sudo's default is assumed instead.
    LISTING_TIMEOUT = 10.seconds

    def timestamp_timeout : Time::Span?
      output = IO::Memory.new
      process = Process.new(Sudo.executable, ["-n", "-l"], input: Process::Redirect::Close,
        output: output, error: Process::Redirect::Close)
      finished = Channel(Nil).new(1)
      spawn do
        process.wait
        finished.send(nil)
      end

      select
      when finished.receive
        SystemSudo.timestamp_timeout_in(output.to_s)
      when timeout(LISTING_TIMEOUT)
        process.terminate rescue nil
        nil
      end
    rescue Error | File::Error | RuntimeError
      nil
    end

    # The shortest lifetime `sudo -l` lists.
    #
    # It prints every matching `Defaults` entry, in sudoers order, and the
    # last one that applies wins — `Defaults timestamp_timeout=15` followed
    # by a stricter `Defaults:alice timestamp_timeout=1` lists both. The
    # first used to be taken, so that account's credential was renewed once a
    # minute against a lifetime of one minute, lapsed, and every privileged
    # step after it failed.
    #
    # The shortest rather than the last, because which entry applies to a
    # given command is sudo's to decide (a `Defaults!` for one command is
    # listed too): renewing more often than needed costs nothing, and less
    # often loses the session. "Never expires" (negative) only counts when
    # nothing listed is shorter.
    def self.timestamp_timeout_in(listing : String) : Time::Span?
      values = listing.scan(TIMESTAMP_TIMEOUT).map(&.[1].to_f)
      return if values.empty?

      finite = values.reject(&.negative?)
      (finite.min? || values.first).minutes
    end

    # sudo's own messages — the prompt, "Sorry, try again" — go wherever sudo
    # sends them, which is the terminal. None of it passes through Fluxion.
    private def converse(*arguments : String) : Bool
      Process.run(Sudo.executable, arguments.to_a, input: Process::Redirect::Inherit,
        output: Process::Redirect::Inherit, error: Process::Redirect::Inherit).success?
    rescue Error | File::Error | RuntimeError
      false
    end

    private def quiet(*arguments : String) : Bool
      Process.run(Sudo.executable, arguments.to_a, input: Process::Redirect::Close,
        output: Process::Redirect::Close, error: Process::Redirect::Close).success?
    rescue Error | File::Error | RuntimeError
      false
    end
  end

  # A sudo that answers from a script, and remembers what it was asked.
  #
  # The counterpart of `FakeShellRunner`: with no arguments it is an account
  # that needs no password, which is what a spec about something else wants.
  class FakeSudo < SudoAuthority
    property? installed : Bool
    property? terminal : Bool
    property? askpass : Bool

    # Whether sudo runs commands without asking, before any authentication.
    property? passwordless : Bool

    # Whether the password typed (or supplied by askpass) is the right one.
    property? accepts : Bool

    # Whether a successful authentication is cached at all.
    property? caches : Bool

    property timestamp_timeout : Time::Span?

    # Every question asked, in order: :ready, :terminal, :askpass, :refresh.
    getter asked = [] of Symbol

    def initialize(@installed = true, @passwordless = true, @terminal = false, @askpass = false,
                   @accepts = true, @caches = true, @timestamp_timeout : Time::Span? = nil)
      @authenticated = false
    end

    def ready? : Bool
      @asked << :ready
      @passwordless || @authenticated
    end

    def authenticate_on_terminal : Bool
      @asked << :terminal
      authenticate
    end

    def authenticate_with_askpass : Bool
      @asked << :askpass
      authenticate
    end

    def refresh : Bool
      @asked << :refresh
      @passwordless || @authenticated
    end

    private def authenticate : Bool
      @authenticated = @accepts && @caches
      @accepts
    end
  end

  # One sudo credential for the whole run.
  #
  # Every privileged command is `sudo -n`, so it can never stop to ask. This
  # is what makes that workable on a machine where sudo wants a password: the
  # password is asked for once, before anything is changed, and the credential
  # sudo caches for it is renewed in the background until the run ends. A
  # forty-minute download, or an AUR helper that calls `sudo` itself at the end
  # of a long build, then finds it still valid.
  #
  # The cache is sudo's, with sudo's rules, and they set the limits:
  #
  # * `timestamp_timeout=0` in sudoers means nothing is cached. There is no
  #   session to keep, and `acquire` says so rather than letting every step
  #   fail on its own.
  # * The credential belongs to the terminal Fluxion runs on (`tty_tickets`,
  #   sudo's default). Commands keep that terminal for exactly this reason.
  #   Without a terminal — the askpass route — sudo keys it to the parent
  #   process instead, so the commands Fluxion starts are covered and a `sudo`
  #   called from inside a script or an AUR helper is not.
  class SudoSession
    enum Refusal
      NotInstalled
      NoTerminal
      Rejected
      Cancelled
      NotKept
    end

    class Unavailable < Error
      getter refusal : Refusal

      def initialize(@refusal : Refusal, message : String)
        super(message)
      end
    end

    # sudo's default when sudoers does not say.
    DEFAULT_TIMESTAMP_TIMEOUT = 5.minutes

    # Renewed three times per lifetime, so two renewals in a row can fail to
    # be scheduled in time — the machine suspended, the scheduler starved —
    # before the credential lapses.
    RENEWALS_PER_LIFETIME = 3
    LONGEST_INTERVAL      = 60.seconds
    SHORTEST_INTERVAL     = 1.second

    # True when sudo asked for a password, on the terminal or through askpass.
    getter? authenticated : Bool = false

    # True once a renewal has failed: sudo no longer holds the credential.
    getter? lost : Bool = false

    # `before_prompt` runs just before sudo takes the terminal, so the caller
    # can say why a password is about to be asked for. `interrupted` answers
    # whether the user pressed Ctrl-C meanwhile; sudo reports that exactly as
    # it reports a wrong password, and the two deserve different words.
    def initialize(@authority : SudoAuthority = SystemSudo.new,
                   @before_prompt : -> Nil = -> { },
                   @interrupted : -> Bool = -> { false })
      @stop = Channel(Nil).new
    end

    # Makes sure privileged commands will run, asking for a password if that
    # is what it takes, then keeps it that way. Raises `Unavailable` when they
    # will not.
    def acquire : Nil
      raise unavailable(Refusal::NotInstalled) unless @authority.installed?

      authenticate unless @authority.ready?
      keep_alive
    end

    # Ends the renewals. The credential itself is left to expire by sudo's own
    # clock, as it would after any `sudo` the user typed.
    def stop : Nil
      @stop.close
    end

    def refresh_interval : Time::Span
      lifetime = @authority.timestamp_timeout || DEFAULT_TIMESTAMP_TIMEOUT
      # Negative means the credential never expires.
      return LONGEST_INTERVAL if lifetime < Time::Span.zero
      (lifetime / RENEWALS_PER_LIFETIME).clamp(SHORTEST_INTERVAL, LONGEST_INTERVAL)
    end

    private def authenticate : Nil
      accepted = if @authority.terminal?
                   @before_prompt.call
                   @authority.authenticate_on_terminal
                 elsif @authority.askpass?
                   @authority.authenticate_with_askpass
                 else
                   raise unavailable(Refusal::NoTerminal)
                 end

      raise unavailable(Refusal::Cancelled) if @interrupted.call
      raise unavailable(Refusal::Rejected) unless accepted
      # sudo took the password and still will not run a command without one:
      # it is not caching credentials at all.
      raise unavailable(Refusal::NotKept) unless @authority.ready?
      @authenticated = true
    end

    private def keep_alive : Nil
      interval = refresh_interval

      spawn do
        loop do
          select
          when @stop.receive?
            break
          when timeout(interval)
            @lost = true unless @authority.refresh
          end
        end
      end
    end

    private def unavailable(refusal : Refusal) : Unavailable
      Unavailable.new(refusal, SudoSession.explain(refusal))
    end

    def self.explain(refusal : Refusal) : String
      case refusal
      in .not_installed?
        "sudo is not installed (or not in a root-owned system directory). " \
        "Install it and allow this account to use it, or run the steps that need root some other way."
      in .no_terminal?
        "sudo needs a password and there is nowhere to ask for it: no terminal, and SUDO_ASKPASS is not set. " \
        "Run fluxion from a terminal, set SUDO_ASKPASS to an askpass helper, " \
        "or give this account a NOPASSWD rule in sudoers."
      in .rejected?
        "sudo did not accept the password."
      in .cancelled?
        "Cancelled at the password prompt."
      in .not_kept?
        "sudo accepted the password but does not cache it (sudoers sets timestamp_timeout=0, " \
        "or something like it), so every privileged command of the run would ask again. " \
        "Allow a non-zero timestamp_timeout for this account, or give it a NOPASSWD rule."
      end
    end
  end
end
