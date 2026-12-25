module Fluxion
  # What a step adds to the environment of everything that runs after it.
  #
  # An installer that puts a binary somewhere a login shell would find it —
  # after the user logs in again — is only half done as far as the run is
  # concerned: the next step needs the tool now. The well-known locations
  # (`~/.cargo/bin`, `~/.local/bin`, ...) are picked up without being asked;
  # this is for the ones nobody could guess, such as a Go unpacked into
  # `~/.go`.
  struct StepExports
    # Directories put in front of `PATH`.
    getter path : Array(String)

    # Variables set for the rest of the run.
    getter variables : Hash(String, String)

    # Files sourced, as a shell would, once they exist: `~/.nvm/nvm.sh`,
    # `~/.cargo/env`. Whatever they export is exported to later steps.
    getter files : Array(String)

    def initialize(
      @path : Array(String) = [] of String,
      @variables : Hash(String, String) = {} of String => String,
      @files : Array(String) = [] of String,
    )
    end

    def self.none : self
      new
    end

    def empty? : Bool
      @path.empty? && @variables.empty? && @files.empty?
    end
  end

  # Included by the step kinds that accept an `exports:` block.
  #
  # A module rather than a method on `Step`: only the kinds that run somebody
  # else's installer can change the environment, and `Executor::RunEnvironment`
  # finds them with `as?` instead of asking every kind a question most of them
  # have no answer to.
  module ExportsEnvironment
    abstract def exports : StepExports
  end
end
