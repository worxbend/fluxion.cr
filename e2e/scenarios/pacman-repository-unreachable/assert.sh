cmd_ok "pacman.conf is byte for byte what it was" \
  sudo cmp /var/tmp/pacman.conf.pristine /etc/pacman.conf
equals "the repository is not configured" \
  "$(pacman-conf --repo-list | grep -cx fluxion-e2e-nowhere)" "0"
path_absent /etc/pacman.conf.fluxion-new
cmd_ok "pacman can still synchronise" sudo pacman -Sy
