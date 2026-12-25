equals "the moved repository is still configured exactly once" \
  "$(pacman-conf --repo-list | grep -cx fluxion-e2e)" "1"
equals "and now points at the declared server" \
  "$(pacman-conf --repo fluxion-e2e | grep '^Server')" "Server = file:///srv/fluxion-e2e-repo"

equals "the retired repository is gone" \
  "$(pacman-conf --repo-list | grep -cx fluxion-e2e-retired)" "0"
equals "the disabled repository was never written as a live section" \
  "$(pacman-conf --repo-list | grep -cx fluxion-e2e-never)" "0"
file_lacks /etc/pacman.conf '^\[fluxion-e2e-(retired|never)\]'

equals "every other repository is where it was" \
  "$(pacman-conf --repo-list | grep -v '^fluxion-e2e')" "$(cat /var/tmp/repositories.before)"
file_contains /etc/pacman.conf '^# a closing remark that belongs to no repository$'
file_contains /etc/pacman.conf '^# the server moved$'
cmd_ok "pacman.conf parses without a warning" bash -c '! pacman-conf 2>&1 >/dev/null | grep .'
file_exists /etc/pacman.conf.fluxion-backup

pkg_installed fluxion-e2e-hello

if [[ "$E2E_STAGE" == final ]]; then
  # What a header without servers breaks is every later sync.
  cmd_ok "pacman can still synchronise" sudo pacman -Sy
fi
