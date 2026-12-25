module Fluxion::Executor
  # Whether there is a systemd manager to talk to — which is not the same as
  # whether `systemctl` is installed.
  #
  # An Arch or CachyOS container, a chroot and an image build all ship the
  # binary while something else is PID 1. There `systemctl start` and every
  # `timedatectl` call fail with "System has not been booted with systemd as
  # init system", and a profile that is correct for the workstation it
  # describes fails its phase for a reason that has nothing to do with it.
  # `enable`, `disable` and `mask` are different: they only arrange symlinks
  # and work with no manager at all, which is how packages enable units in an
  # image. So the question this answers decides which half of a unit's
  # declaration can be acted on.
  module SystemdManager
    extend self

    # What sd_booted(3) tests: the directory systemd creates when it is PID 1.
    SYSTEM_MARKER = "/run/systemd/system"

    USER_RUNTIME_ROOT = "/run/user"

    # Set by specs to describe a host they are not running on: nil asks the
    # real one. Process-wide, like the answer itself.
    class_property assumed : Bool? = nil

    def running?(scope : SystemdScope) : Bool
      assumed = @@assumed
      return assumed unless assumed.nil?
      return false unless Dir.exists?(SYSTEM_MARKER)

      scope.system? || !user_runtime_dir.nil?
    end

    # Why `running?` said no, in words fit for a skip reason.
    def absence(scope : SystemdScope) : String
      return "systemd is not running here" if scope.system? || !Dir.exists?(SYSTEM_MARKER)
      "no systemd user manager is running for this user"
    end

    # Where the user manager listens, when there is one. A login session has
    # it in XDG_RUNTIME_DIR; a shell reached through `su` or a bare `ssh
    # host command` often has the manager running and the variable unset.
    def user_runtime_dir : String?
      candidate = ENV["XDG_RUNTIME_DIR"]?.presence || File.join(USER_RUNTIME_ROOT, Host.effective_uid)
      File.exists?(File.join(candidate, "systemd", "private")) ? candidate : nil
    end

    # What `systemctl --user` needs to find that manager when the session did
    # not provide it. Empty when the environment is already right — or when
    # there is no manager, where the offline verbs need nothing.
    def user_environment : Hash(String, String)
      environment = {} of String => String
      return environment if ENV["XDG_RUNTIME_DIR"]?.presence

      user_runtime_dir.try { |directory| environment["XDG_RUNTIME_DIR"] = directory }
      environment
    end
  end
end
