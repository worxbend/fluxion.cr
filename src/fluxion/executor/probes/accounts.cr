module Fluxion::Executor
  # The user's login shell.
  class DefaultShellProbe < Probe
    def supports?(item : StepItem) : Bool
      item.item_type.default_shell?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      user = Host.require_target_user
      result = runner.run(Command.new(["getent", "passwd", user], timeout: 5.seconds))
      unless result.success?
        return InstallationStatus::Unknown.new(item.key, "getent passwd #{user} exited #{result.exit_code}")
      end

      fields = result.stdout.strip.split(':')
      unless fields.size >= 7
        return InstallationStatus::Unknown.new(item.key, "unexpected getent output")
      end

      current = fields[6]
      return InstallationStatus::InstalledByProbe.new(item.key, current) if same_shell?(current, item.key)
      InstallationStatus::NotInstalled.new(item.key, "drifted: is #{current.presence || "unset"}, want #{item.key}")
    end

    # /bin is a symlink to /usr/bin on Arch and Fedora, so an account on
    # /bin/zsh already has the /usr/bin/zsh a profile asks for. Calling that
    # drift would rewrite /etc/passwd to say the same thing differently.
    #
    # Only the directory is resolved. The file itself must keep its name:
    # /usr/bin/sh is a symlink to bash, and a shell decides how to behave from
    # the name it was started under, so sh and bash are not the same shell
    # however the link resolves.
    private def same_shell?(current : String, wanted : String) : Bool
      return true if current == wanted
      return false if current.empty?

      located(current) == located(wanted)
    rescue File::Error
      false
    end

    private def located(shell : String) : String
      File.join(File.realpath(File.dirname(shell)), File.basename(shell))
    end
  end

  # Group membership, read from the group database.
  class UserGroupProbe < Probe
    def supports?(item : StepItem) : Bool
      item.item_type.user_group?
    end

    def probe(item : StepItem, runner : ShellRunner) : InstallationStatus
      user, group = UserGroupsStep.split_item_key(item.key)
      target = user.presence || Host.require_target_user

      result = runner.run(Command.new(["id", "-nG", target], timeout: PROBE_TIMEOUT))
      unless result.success?
        return InstallationStatus::Unknown.new(item.key, "id -nG #{target} exited #{result.exit_code}")
      end

      member = result.stdout.split(/\s+/).any? { |name| name == group }
      member ? InstallationStatus::InstalledByProbe.new(item.key) : InstallationStatus::NotInstalled.new(item.key)
    end
  end
end
