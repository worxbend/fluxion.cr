pkg_installed base-devel git ripgrep fd bat zsh podman flatpak
cmd_ok "paru is installed" paru --version
pkg_installed visual-studio-code-bin google-chrome
cmd_ok "the AUR packages are foreign" pacman -Qqm visual-studio-code-bin google-chrome

cmd_ok "flathub is a system remote" grep -qx flathub <(flatpak remotes --system --columns=name)
equals "both applications are installed system-wide" \
  "$(flatpak list --system --app --columns=application | sort | tr '\n' ' ')" \
  "com.github.tchx84.Flatseal org.mozilla.firefox "
equals "nothing was installed for the user" "$(flatpak list --user --columns=application 2>/dev/null)" ""
