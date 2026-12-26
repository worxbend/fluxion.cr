module Fluxion::Config
  # Turns one `spec:` payload into a `Step`.
  #
  # The entry point is `build_kind`, reached from the kind a step declared.
  # Dispatch is a single table so the set of supported kinds cannot drift
  # between what `validate` accepts, what `kinds` lists, and what the executor
  # can actually run.
  module StepParser
    extend self

    # One branch per supported step type. Splitting the table would only
    # relocate the branching somewhere less obvious to read.
    #
    # ameba:disable Metrics/CyclomaticComplexity
    protected def build(context : Context, node : Node, kind : String, name : String, description : String?, probe : String?) : Step?
      case kind
      when "tool-packages"      then tool_packages(context, node, name, description, probe)
      when "system-update"      then system_update(context, node, name, description, probe)
      when "apt-repository"     then apt_repository(context, node, name, description, probe)
      when "rpm-repository"     then rpm_repository(context, node, name, description, probe)
      when "zypper-repository"  then zypper_repository(context, node, name, description, probe)
      when "pacman-repository"  then pacman_repository(context, node, name, description, probe)
      when "flatpak-remote"     then flatpak_remote(context, node, name, description, probe)
      when "aur-helper"         then aur_helper_step(context, node, name, description, probe)
      when "gpg-key"            then gpg_key(context, node, name, description, probe)
      when "binstaller-profile" then binstaller(context, node, name, description, probe)
      when "nerd-fonts"         then nerd_fonts(context, node, name, description, probe)
      when "dotbot"             then dotbot(context, node, name, description, probe)
      when "toolchain"          then toolchain(context, node, name, description, probe)
      when "oh-my-zsh"          then oh_my_zsh(context, node, name, description, probe)
      when "shell-script"       then shell_script(context, node, name, description, probe)
      when "shell-command"      then shell_command(context, node, name, description, probe)
      when "shell-reload"       then shell_reload(context, node, name, description)
      when "default-shell"      then default_shell(context, node, name, description, probe)
      when "assert"             then assert_step(context, node, name, description)
      when "manual"             then manual(context, node, name, description, probe)
      when "user-groups"        then user_groups(context, node, name, description, probe)
      when "git-config"         then git_config(context, node, name, description, probe)
      when "git-repo"           then git_repo(context, node, name, description, probe)
      when "systemd-unit"       then systemd_unit(context, node, name, description, probe)
      when "system-setting"     then system_setting(context, node, name, description, probe)
      end
    end
  end
end
