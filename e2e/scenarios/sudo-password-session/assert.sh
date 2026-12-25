equals "the password was asked for exactly once" \
  "$(grep -c '\[sudo\] password for' "$E2E_OUT/apply.out")" "1"
output_lacks apply 'a password is required'
# The password is typed into sudo's own no-echo prompt and goes nowhere else.
output_lacks apply "$E2E_SUDO_PASSWORD"
cmd_fails "no state file holds the password" grep -rq "$E2E_SUDO_PASSWORD" "$E2E_STATE_DIR"

pkg_installed tree
file_exists "$HOME/e2e-slow-done"
dir_exists /opt/e2e-session
file_owner /opt/e2e-session root:root
dir_exists /opt/e2e-session-nested
file_content /etc/e2e-sudo-session.conf $'written=as-root\n'

# --- the same thing through the TUI -------------------------------------------
#
# The selector comes first, because what needs root depends on what is
# selected; sudo then asks on the ordinary screen, between the selector and
# the run view, and the run view takes over once it has its answer.

set +e
TERM=xterm-256color /e2e/lib/pty-run --timeout 120 \
  --once 'enter\s*run' '\r' \
  --on '\[sudo\] password for [^:]*: ' "$E2E_SUDO_PASSWORD\n" \
  --once 'to\s*leave' 'q' \
  -- fluxion apply -c "$E2E_SCENARIO_DIR/tui.yaml" >"$E2E_OUT/tui.out" 2>&1 </dev/null
tui_exit=$?
set -e

equals "tui: exit code" "$tui_exit" "0"
equals "tui: the password was asked for exactly once" \
  "$(grep -a -c '\[sudo\] password for' "$E2E_OUT/tui.out")" "1"
cmd_ok "tui: said why before sudo asked" grep -a -q '1 step needs root (root-directory)' "$E2E_OUT/tui.out"
dir_exists /opt/e2e-session-tui
file_owner /opt/e2e-session-tui root:root
