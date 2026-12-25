# Root for the harness itself. Sourced by scenario.sh and assert.sh.
# shellcheck shell=bash
#
# A scenario may run with a test user whose sudo wants a password
# (`SUDO=password`), and then a bare `sudo` in a setup or assert script would
# stop to ask for one. `as_root` goes through the single NOPASSWD rule that
# mode leaves in place. It never creates a sudo credential, so it cannot make
# a password prompt Fluxion owes the user disappear.

# The test user's password under SUDO=password.
export E2E_SUDO_PASSWORD="e2e-pass"

# as_root CMD [ARG...]
as_root() { sudo -n /e2e/lib/as-root "$@"; }
