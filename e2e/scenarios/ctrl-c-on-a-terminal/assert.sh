# interrupted WHO once|twice — an apply on a terminal, with Ctrl-C typed once
# the slow item's command is running (it says so itself: the item's name is on
# the screen before anything has been started), and for `twice` again as soon
# as Fluxion has answered the first.
interrupted() {
  local who=$1 presses=$2 name="ctrl-c-$1-$2"
  local keys=(--once 'started-[0-9]+' '\x03')
  [[ "$presses" == twice ]] && keys+=(--once 'press Ctrl-C again' '\x03')
  set +e
  /e2e/lib/pty-run --timeout 60 "${keys[@]}" \
    -- fluxion apply --no-tui --show-output -c "$E2E_SCENARIO_DIR/as-$who.yaml" 2>&1 </dev/null |
    tr -d '\r' >"$E2E_OUT/$name.out"
  echo "${PIPESTATUS[0]}" >"$E2E_OUT/$name.exit"
  set -e
  sed 's/^/  | /' "$E2E_OUT/$name.out"
}

fresh() {
  rm -f "$HOME"/e2e-ctrl-c-*
  as_root rm -f /opt/e2e-ctrl-c-finished
  rm -rf "$E2E_STATE_DIR"
}

# --- once, your own command: it finishes, and nothing after it starts ---------
#
# The command leads a process group of its own, so the terminal's interrupt
# goes to Fluxion and not to it.

interrupted user once
exit_is ctrl-c-user-once 130
output_contains ctrl-c-user-once 'Stopping after the current step; press Ctrl-C again to interrupt it'
output_contains ctrl-c-user-once 'slow-item \.\.\. .* ok'
file_exists "$HOME/e2e-ctrl-c-finished"
path_absent "$HOME/e2e-ctrl-c-later-user"
output_contains ctrl-c-user-once 'Resume with: fluxion apply'

# --- once, a command running through sudo: it hears the key itself ------------
#
# sudo stays in the terminal's foreground group, as it does under a shell, so
# the first Ctrl-C reaches what it runs directly. That is pacman's own clean
# way out — it rolls back and releases its lock — and the run still ends the
# clean way: state saved, nothing later started, nothing left behind.

fresh
interrupted root once
exit_is ctrl-c-root-once 130
output_contains ctrl-c-root-once 'slow-item \.\.\. .* failed \(exit 130\)'
output_contains ctrl-c-root-once 'Stopped at your request; state was saved'
path_absent /opt/e2e-ctrl-c-finished
path_absent "$HOME/e2e-ctrl-c-later-root"
equals "once, as root: nothing was left running" "$(pgrep -a -x sleep | grep -E ' 6$' || true)" ""

# --- twice: the running command is stopped, whoever it runs as -----------------

fresh
interrupted user twice
exit_is ctrl-c-user-twice 130
output_contains ctrl-c-user-twice 'Interrupting the running command'
output_contains ctrl-c-user-twice 'slow-item \.\.\. .* failed \(exit 130\)'
output_contains ctrl-c-user-twice 'Stopped at your request; state was saved'
path_absent "$HOME/e2e-ctrl-c-finished"
path_absent "$HOME/e2e-ctrl-c-later-user"

fresh
interrupted root twice
exit_is ctrl-c-root-twice 130
output_contains ctrl-c-root-twice 'Stopped at your request; state was saved'
path_absent /opt/e2e-ctrl-c-finished
path_absent "$HOME/e2e-ctrl-c-later-root"

equals "twice: nothing was left running" "$(pgrep -a -x sleep | grep -E ' 6$' || true)" ""
