fingerprint="$(cat /var/tmp/fluxion-e2e-repo.asc.fingerprint)"

equals "the repository is configured once" \
  "$(pacman-conf --repo-list | grep -cx fluxion-e2e)" "1"
equals "with the declared server" \
  "$(pacman-conf --repo fluxion-e2e | grep '^Server')" "Server = file:///srv/fluxion-e2e-repo"
cmd_ok "pacman.conf still parses" pacman-conf
file_mode /etc/pacman.conf 644
file_owner /etc/pacman.conf root:root

# Nothing that was there before was touched: the old file plus a section.
equals "no line of the original pacman.conf was removed or changed" \
  "$(diff /var/tmp/pacman.conf.pristine /etc/pacman.conf | grep -c '^<')" "0"
cmd_ok "the previous pacman.conf is kept as a backup" \
  sudo cmp /var/tmp/pacman.conf.pristine /etc/pacman.conf.fluxion-backup

cmd_ok "pacman knows the key" pacman-key --list-keys "$fingerprint"
cmd_ok "and trusts it" bash -c \
  "pacman-key --list-keys '$fingerprint' | grep -Eq '\[ *(full|ultimate) *\]'"

pkg_installed fluxion-e2e-hello fluxion-e2e-world
equals "the package runs" "$(fluxion-e2e-hello)" "fluxion-e2e-hello 1"

# Synchronising without upgrading is how a partial upgrade starts.
file_lacks /var/log/pacman.log "Running '[^ ]*pacman -Sy( --noconfirm)?'"
