# no_leftovers WHAT — nothing the run started is still running, and pacman's
# database is not locked.
no_leftovers() {
  # Not a moment's grace: the claim is that they are gone by the time Fluxion
  # says the command timed out.
  equals "$1: no sleep outlived it" "$(pgrep -a -x sleep | grep -E ' 360[1-5]$' || true)" ""
  equals "$1: no pacman outlived it" "$(pgrep -a -x pacman || true)" ""
  path_absent /var/lib/pacman/db.lck
}

# --- timeouts: the runner's own apply -------------------------------------------

no_leftovers "timeouts"
equals "every command was reported as timed out" "$(grep -c 'timed out after' "$E2E_OUT/apply.out")" "4"
output_lacks apply 'could not be stopped'
pkg_absent lsof

# --- an interrupt in the middle of a pacman download ----------------------------
#
# No terminal here, so the signals go to Fluxion alone, as they do for the
# TUI or a `kill` from another shell; pacman only hears what Fluxion tells it.

fluxion apply --no-tui -c "$E2E_SCENARIO_DIR/interrupted.yaml" >"$E2E_OUT/interrupted.out" 2>&1 </dev/null &
fluxion_pid=$!

for _ in $(seq 1 200); do
  [[ -e /var/lib/pacman/db.lck ]] && pgrep -x pacman >/dev/null && break
  sleep 0.1
done
cmd_ok "pacman is running and holds the lock" test -e /var/lib/pacman/db.lck

kill -INT "$fluxion_pid"
sleep 2
# The first interrupt only asks the run to stop after the current item.
cmd_ok "one interrupt leaves the running pacman alone" pgrep -x pacman
cmd_ok "one interrupt leaves Fluxion waiting for it" kill -0 "$fluxion_pid"

kill -INT "$fluxion_pid"
code=0
wait "$fluxion_pid" || code=$?
sed 's/^/    /' "$E2E_OUT/interrupted.out"

equals "second interrupt: exit code" "$code" "130"
no_leftovers "second interrupt"
file_contains "$E2E_OUT/interrupted.out" 'Stopping after the current step; press Ctrl-C again to interrupt it'
file_contains "$E2E_OUT/interrupted.out" 'Interrupting the running command'
file_contains "$E2E_OUT/interrupted.out" 'Interrupt signal received'
file_contains "$E2E_OUT/interrupted.out" 'Stopped at your request'
pkg_absent lsof

# --- the TUI: stop, then stop the command too --------------------------------
#
# In the TUI Ctrl-C is a key, not a signal. The first `q` asks the run to stop
# after the current item — which here would be ten minutes away — and the
# second stops the item itself. The header only names a step once it is
# running ("sleeper · napping"), so that is what the first `q` waits for. The
# patterns are short on purpose: the TUI repaints only the cells that changed,
# so a character that happens to equal the one it replaces never arrives.

set +e
TERM=xterm-256color /e2e/lib/pty-run --timeout 90 \
  --once 'enter\s*run' '\r' \
  --once '·\s*napping' 'q' \
  --once 'again\s*interrupts\s*it' 'q' \
  --once 'to\s*leave' 'q' \
  -- fluxion apply -c "$E2E_SCENARIO_DIR/tui.yaml" >"$E2E_OUT/tui.out" 2>&1 </dev/null
tui_exit=$?
set -e

equals "tui, stopped twice: exit code" "$tui_exit" "130"
equals "tui, stopped twice: the command is gone" "$(pgrep -a -x sleep | grep -E ' 3611$' || true)" ""
# The screen that said "stopping" is gone; the ordinary one has to say what
# happened, where the output is and how to carry on.
cmd_ok "tui, stopped twice: says so after the screen closed" \
  grep -a -q 'Stopped at your request; state was saved' "$E2E_OUT/tui.out"
cmd_ok "tui, stopped twice: names the log" grep -a -q 'fluxion/runs/.*\.log' "$E2E_OUT/tui.out"
cmd_ok "tui, stopped twice: says how to resume" grep -a -q 'Resume with:' "$E2E_OUT/tui.out"

# --- and the machine is still one pacman can work on ---------------------------

as_root cp /etc/pacman.conf.live /etc/pacman.conf
as_root cp /etc/pacman.d/mirrorlist.live /etc/pacman.d/mirrorlist
if as_root test -f /etc/pacman.d/cachyos-mirrorlist.live; then
  as_root cp /etc/pacman.d/cachyos-mirrorlist.live /etc/pacman.d/cachyos-mirrorlist
fi

cmd_ok "the same profile applies once the mirror answers" \
  fluxion apply --no-tui -c "$E2E_SCENARIO_DIR/interrupted.yaml"
pkg_installed lsof
