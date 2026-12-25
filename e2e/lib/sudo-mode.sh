#!/usr/bin/env bash
# Sets up how the test user gets root. Run as root in a fresh scenario
# container by e2e/run.sh, before the scenario starts.
#
#   sudo-mode.sh nopasswd   passwordless sudo, as the image ships (default)
#   sudo-mode.sh password   sudo asks for the password, like a workstation
#
# In `password` mode sudo is what a default Arch or CachyOS install has: the
# user may run anything, after typing a password, and the credential is
# cached per terminal for sudo's default five minutes. A scenario changes the
# rest from its setup.sh, e.g.
#
#   echo 'Defaults timestamp_timeout=0.2' | as_root tee /etc/sudoers.d/20-scenario
set -euo pipefail

# shellcheck source=e2e/lib/root.sh
source /e2e/lib/root.sh

case "${1:-nopasswd}" in
  nopasswd) ;;
  password)
    echo "tester:$E2E_SUDO_PASSWORD" | chpasswd
    # The second rule is the harness's own way in (as_root). A rule for one
    # command leaves `sudo -n true`, `sudo -v` and every command Fluxion runs
    # asking for the password.
    cat >/etc/sudoers.d/10-tester <<'SUDOERS'
tester ALL=(ALL:ALL) ALL
tester ALL=(root) NOPASSWD: /e2e/lib/as-root
SUDOERS
    chmod 0440 /etc/sudoers.d/10-tester
    visudo --check --quiet
    # pam_faillock locks an account for ten minutes after three wrong
    # passwords, which would turn the wrong-password test into a failure of
    # whatever runs after it.
    echo 'deny = 0' >>/etc/security/faillock.conf
    ;;
  *)
    echo "sudo-mode.sh: unknown mode '$1' (nopasswd, password)" >&2
    exit 2
    ;;
esac
