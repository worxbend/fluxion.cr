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

if [[ "$E2E_STAGE" == final ]]; then
  # The section without its database: what a run leaves behind when it is
  # stopped, or its upgrade fails, between writing pacman.conf and the end
  # of the synchronisation. pacman can install nothing from the repository
  # until it is synchronised, so the text of pacman.conf is not the answer.
  as_root find /var/lib/pacman/sync -name 'fluxion-e2e.db*' -delete
  fluxion_run status-unsynchronised status -c "$E2E_PROFILE"
  output_contains status-unsynchronised 'fluxion-e2e.*no database'
  fluxion_run resynchronise apply -c "$E2E_PROFILE"
  exit_is resynchronise 0
  file_exists /var/lib/pacman/sync/fluxion-e2e.db
  # And pacman.conf was not written again to get there.
  equals "the repository is still configured once" \
    "$(pacman-conf --repo-list | grep -cx fluxion-e2e)" "1"
fi
