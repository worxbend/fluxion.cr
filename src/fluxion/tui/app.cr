module Fluxion::TUI
  # Drives the terminal UI: select, then run, then report.
  #
  # The terminal is put into raw mode and the alternate screen only while a
  # screen is actually being drawn, and always restored — including on an
  # exception — so a crash never leaves the user with an invisible cursor and
  # no echo.
  class App
    # 20 frames a second. Fast enough that a spinner reads as a spinner and a
    # gradient as a slide rather than a stutter, slow enough that a full-screen
    # diff is nowhere near the cost of the run it is describing.
    FRAME_INTERVAL = 50.milliseconds

    def initialize(@profile : Profile, @options : Executor::RunOptions, @resume : Resume = Resume.none)
    end

    # True when the terminal can support the UI at all.
    def self.available? : Bool
      STDOUT.tty? && STDIN.tty?
    end

    record Outcome, summary : Executor::RunSummary, cancelled : Bool

    # `profile` is what the selector offers: the caller has already taken out
    # what `--phase` and `--from-phase` exclude.
    #
    # `between_screens` runs after the selector has given the terminal back
    # and before the run screen takes it, with what was selected and the
    # options that run it. It is where sudo asks for its password, so nothing
    # of this app may be reading the keyboard while it runs.
    def run(orchestrator : Executor::Orchestrator, cancellation : CancellationSignal,
            between_screens : (Profile, Executor::RunOptions -> Nil)? = nil) : Outcome?
      selection = Selection.new(@profile)

      return unless choose(selection)
      profile = selection.apply
      options = App.options_for(@options, profile, selection.everything?)

      between_screens.try { |hook| KeyReader.paused { hook.call(profile, options) } }

      execute(profile, options, orchestrator, cancellation)
    end

    # The options that run what the selector left.
    #
    # Untouched, the selection is the profile as given and the options stand.
    # With something taken out, the run is the phases that are left and
    # nothing else decides it: `--from-phase` naming a phase the user then
    # deselected is not an unknown phase, and a run of part of a profile has
    # not finished the profile, so it does not clear the resume point.
    def self.options_for(options : Executor::RunOptions, selected : Profile, everything : Bool) : Executor::RunOptions
      everything ? options : options.restricted_to(selected.phases.map(&.name))
    end

    # Keys, read on their own fiber, for every screen this app shows.
    #
    # Memoised so the whole run shares one reader rather than starting a fresh
    # one per screen — see `App.start_key_reader` for why that matters.
    private def keys : Channel(CryTUI::KeyEvent)
      @keys ||= App.start_key_reader
    end

    @keys : Channel(CryTUI::KeyEvent)? = nil

    # Starts a fiber that reads STDIN and publishes the keypresses it decodes
    # on the returned channel.
    #
    # Input and animation cannot both own the loop: a screen that blocks on
    # `read` stops animating between keypresses, and one that polls with a
    # timeout burns the CPU. Keys arrive on a channel instead, and each screen
    # waits for whichever comes first — a key or the next frame deadline.
    #
    # Call this once per process, never once per screen. A fiber blocked in
    # `STDIN.read` cannot be called off, so a second reader started for the
    # execution screen left two fibers racing for the same keyboard — and the
    # one still holding the selector's channel won often enough that keys
    # pressed during the run simply vanished.
    def self.start_key_reader(capacity : Int32 = 64) : Channel(CryTUI::KeyEvent)
      KeyReader.start(capacity)
    end

    # The fiber behind `start_key_reader`, and the means to make it let go of
    # the keyboard for a while.
    #
    # Between the two screens sudo may ask for a password. It reads the
    # terminal itself; a reader of ours still waiting on the same terminal
    # would race it for every line typed, and could win — which would both
    # break the prompt and put the password in this process, the one place it
    # must never be. A blocked read cannot be called off, so the reader never
    # blocks for long: it waits `IDLE` at a time and looks at `@@paused`
    # between waits, and `paused` does not return control to its block until
    # the reader has said it is no longer in a read.
    module KeyReader
      IDLE = 50.milliseconds

      @@paused = false
      @@parked = true
      @@started = false

      def self.start(capacity : Int32) : Channel(CryTUI::KeyEvent)
        keys = Channel(CryTUI::KeyEvent).new(capacity)
        @@started = true
        @@parked = false
        STDIN.read_timeout = IDLE

        spawn do
          parser = CryTUI::InputParser.new
          buffer = Bytes.new(1024)
          loop do
            next park if @@paused
            @@parked = false

            read = read_keys(buffer)
            next unless read
            break if read.zero?
            parser.feed(String.new(buffer[0, read])).each do |event|
              keys.send(event) if event.is_a?(CryTUI::KeyEvent)
            end
          end
        rescue IO::Error
          # The terminal went away mid-run. The draw loop notices when the
          # channel stops producing and carries on animating, which is the same
          # thing that happens when nobody is typing.
        ensure
          @@parked = true
        end

        keys
      end

      # Runs the block with the keyboard left alone.
      def self.paused(& : ->) : Nil
        @@paused = true
        until @@parked || !@@started
          sleep 5.milliseconds
        end
        begin
          yield
        ensure
          @@paused = false
        end
      end

      private def self.park : Nil
        @@parked = true
        sleep IDLE
      end

      # Bytes read, zero at end of input, nil when `IDLE` passed with nothing
      # typed.
      private def self.read_keys(buffer : Bytes) : Int32?
        STDIN.read(buffer)
      rescue IO::TimeoutError
        nil
      end
    end

    # Returns false when the user cancelled.
    private def choose(selection : Selection) : Bool
      screen = SelectorScreen.new(selection, @resume)
      outcome = SelectorScreen::Outcome::Continue

      terminal do |terminal|
        loop do
          terminal.draw { |frame| screen.render(frame) }

          select
          when event = keys.receive
            outcome = screen.handle(event)
            break unless outcome.continue?
          when timeout(FRAME_INTERVAL)
            # Nothing pressed; redraw the next animation frame.
          end
        end
      end

      outcome.run?
    end

    private def execute(profile : Profile, options : Executor::RunOptions,
                        orchestrator : Executor::Orchestrator,
                        cancellation : CancellationSignal) : Outcome
      mode = options.dry_run? ? "dry-run" : options.probe_only? ? "probe-only" : "live"
      screen = ExecutionScreen.new(profile, mode)
      summary = Executor::RunSummary.new
      failure = nil.as(Exception?)

      # The run happens on its own fiber so the UI keeps repainting while a
      # long package install blocks.
      done = Channel(Nil).new
      spawn do
        summary = orchestrator.run(profile, options, screen, cancellation)
      rescue error
        failure = error
      ensure
        screen.finish
        done.send(nil)
      end

      drive(screen, cancellation, done)

      raise failure.not_nil! if failure

      Outcome.new(summary, cancellation.cancelled?)
    end

    # Draws the execution screen until the run ends and the user has read the
    # summary.
    #
    # The screen is held after the run finishes rather than torn down with it:
    # a summary that vanished the instant the last item completed would be
    # useless, and the output of every step is still there to be read.
    private def drive(screen : ExecutionScreen, cancellation : CancellationSignal,
                      done : Channel(Nil)) : Nil
      leaving = false

      terminal do |terminal|
        until leaving
          terminal.draw { |frame| screen.render(frame) }

          select
          when event = keys.receive
            case screen.handle(event)
            when .cancel?
              # Cooperative: the executor stops at the next item boundary, and
              # the screen says so meanwhile. Asked a second time, the command
              # that is running is stopped as well — on a fiber of its own,
              # because stopping waits and the screen has to keep drawing.
              unless cancellation.cancel
                spawn { Executor::SystemShellRunner.stop_running }
              end
              screen.cancelling
            when .exit?
              # Only once there is nothing left to stop. Before that the same
              # key means "stop the run", which the branch above handled.
              leaving = screen.finished?
            end
          when done.receive
            # The run is over. The screen stays up until it is dismissed.
          when timeout(FRAME_INTERVAL)
            # Nothing pressed; redraw the next animation frame.
          end
        end

        # One last frame, so what is left on screen is the final state rather
        # than whatever was drawn just before the key that dismissed it.
        terminal.draw { |frame| screen.render(frame) }
      end
    end

    # Enters the alternate screen in raw mode and always restores both.
    # The terminal currently in the alternate screen, if any. Only ever one:
    # screens are entered and left one at a time.
    @@entered : CryTUI::Terminal? = nil
    @@restore_installed = false

    def self.terminal(& : CryTUI::Terminal ->) : Nil
      backend = CryTUI::AnsiBackend.for_terminal(STDOUT, STDOUT)
      terminal = CryTUI::Terminal.new(backend)

      install_emergency_restore
      @@entered = terminal
      begin
        terminal.run(STDIN) { |active| yield active }
      ensure
        @@entered = nil
      end
    end

    # `Terminal#run` and `IO::FileDescriptor#raw` both restore through `ensure`,
    # which covers a normal return and an exception but not `exit` — and a
    # second Ctrl-C during `apply` exits straight from the signal-handling
    # fiber. That left the user in the alternate screen with echo off and the
    # cursor hidden, having to type `reset` blind, which is exactly what this
    # class's header comment promises never happens.
    #
    # Registered once per process; `Terminal#stop` and `cooked!` are both
    # no-ops when there is nothing to undo.
    private def self.install_emergency_restore : Nil
      return if @@restore_installed
      @@restore_installed = true

      at_exit do
        @@entered.try(&.stop)
        STDIN.cooked! rescue nil
      end
    end

    private def terminal(& : CryTUI::Terminal ->) : Nil
      App.terminal { |active| yield active }
    end
  end
end
