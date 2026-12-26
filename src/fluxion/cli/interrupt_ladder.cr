module Fluxion::CLI
  # What each Ctrl-C of a run asks for.
  #
  # The first: stop after the current item. The second: stop the command
  # that item is running. The third: exit, now.
  #
  # The second used to be "exit, now" whenever it found no command running —
  # between two commands of one item, between a probe and the install it
  # leads to. The run was by then a moment from stopping cleanly, and was
  # ended outside that path instead: no summary, no resume hint, the run log
  # left without its last line. Such a press now waits for the clean stop it
  # was about to get; pressing again still exits, or stops a command that
  # has started since.
  class InterruptLadder
    enum Step
      StopAfterItem
      StopCommand
      Wait
      Exit
    end

    @stopped_command = false
    @waited = false

    # `first` is whether this press is the one that cancelled the run;
    # `running`, whether a command is in flight right now.
    def press(first : Bool, running : Bool) : Step
      return Step::StopAfterItem if first

      if running && !@stopped_command
        @stopped_command = true
        Step::StopCommand
      elsif @stopped_command || @waited
        Step::Exit
      else
        @waited = true
        Step::Wait
      end
    end
  end
end
