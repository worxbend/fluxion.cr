module Fluxion::CLI
  # A profile path, and how Fluxion came to use it.
  struct ProfileLocation
    enum Source
      Flag
      Environment
      WorkingDirectory
      Default

      # How the source reads after "Using profile PATH".
      def label : String
        case self
        in .flag?              then "-c"
        in .environment?       then ProfileLocator::ENVIRONMENT
        in .working_directory? then "found in the current directory"
        in .default?           then "the default profile"
        end
      end
    end

    getter path : String
    getter source : Source

    def initialize(@path : String, @source : Source)
    end
  end

  # Decides which profile a command works on when `-c` does not say.
  #
  # The order goes from the most deliberate statement to the least: the flag,
  # then `FLUXION_CONFIG`, then a profile sitting in the current directory —
  # the dotfiles-repository case, where `cd` is the statement — and last the
  # per-user default. A single hard-coded path used to be the only answer,
  # which made every profile kept anywhere else cost a `-c` on every command.
  module ProfileLocator
    extend self

    ENVIRONMENT = "FLUXION_CONFIG"

    # Looked for in the working directory, in this order.
    LOCAL_NAMES = %w[fluxion.yaml fluxion.yml]

    def locate(explicit : String?, directory : String = Dir.current) : ProfileLocation
      return ProfileLocation.new(explicit, ProfileLocation::Source::Flag) if explicit

      if named = ENV[ENVIRONMENT]?.presence
        return from_environment(named)
      end

      LOCAL_NAMES.each do |name|
        candidate = File.join(directory, name)
        return ProfileLocation.new(candidate, ProfileLocation::Source::WorkingDirectory) if File.file?(candidate)
      end

      default = Paths.default_profile
      return ProfileLocation.new(default, ProfileLocation::Source::Default) if File.exists?(default)

      raise Failure.configuration(not_found_message(default))
    end

    # A variable naming a file that is not there is reported as exactly that:
    # falling through to the next candidate would apply a different profile
    # from the one the user configured.
    private def from_environment(named : String) : ProfileLocation
      path = File.expand_path(named, home: Host.home)
      unless File.exists?(path)
        raise Failure.configuration("#{ENVIRONMENT} names #{path}, which does not exist. " \
                                    "Fix or unset the variable, or pass -c FILE.")
      end
      ProfileLocation.new(path, ProfileLocation::Source::Environment)
    end

    private def not_found_message(default : String) : String
      String.build do |io|
        io << "No profile found. Looked for:\n"
        io << "  $" << ENVIRONMENT << " (not set)\n"
        LOCAL_NAMES.each { |name| io << "  ./" << name << '\n' }
        io << "  " << default << '\n'
        io << "Create one with 'fluxion generate' (a starter) or 'fluxion import all' " \
              "(what this machine has installed), or pass -c FILE."
      end
    end
  end
end
