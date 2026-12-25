cmd_ok "paru is installed" paru --version
if grep -q '^ID=cachyos' /etc/os-release; then
  cmd_ok "paru came from a repository" pacman -Qqn paru
else
  cmd_ok "paru was built from the AUR" pacman -Qqm paru-bin
fi

pkg_installed shellcheck-bin tty-clock-git
cmd_ok "shellcheck runs" shellcheck --version
# Both came from the AUR: pacman calls them foreign.
equals "foreign packages" \
  "$(pacman -Qqm | grep -Ex 'shellcheck-bin|tty-clock-git' | sort | tr '\n' ' ')" \
  "shellcheck-bin tty-clock-git "
state_has paru
state_has shellcheck-bin
state_has tty-clock-git

if [[ "$E2E_STAGE" == apply ]]; then
  # No review, no diff and no question reached the log: the run is unattended.
  output_lacks apply 'Proceed to review'
fi
