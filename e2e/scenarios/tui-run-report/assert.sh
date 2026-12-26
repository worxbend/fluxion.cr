# The interface is driven once, after the runner has finished with
# profile.yaml: these runs fail, pause and resume, and cannot be made twice.

file_content "$HOME/tui-runs" $'ran\n'
[[ "$E2E_STAGE" == final ]] || exit 0

runs="$HOME/.local/state/fluxion/runs"
run_logs() { find "$runs" -type f 2>/dev/null | wc -l; }

# after_screen — what a terminal still shows once a full-screen program has
# left: the text written after the last switch back from the alternate
# screen, with colours and carriage returns taken out.
after_screen() {
  python3 -c '
import re, sys
seen = sys.stdin.buffer.read()
left = seen.rfind(b"\x1b[?1049l")
rest = seen[left + 8:] if left >= 0 else b""
rest = re.sub(rb"\x1b\[[0-?]*[ -/]*[@-~]", b"", rest).replace(b"\r", b"")
sys.stdout.buffer.write(rest)'
}

# on_tui NAME [PTY-RUN OPTIONS...] -- FLUXION ARGS...
# Everything the terminal was sent goes to NAME.raw, what is left on the
# ordinary screen afterwards to NAME.out, the exit code to NAME.exit.
on_tui() {
  local name=$1
  shift
  local -a typing=()
  while [ "$1" != "--" ]; do
    typing+=("$1")
    shift
  done
  shift
  # Several of these runs are meant to fail; the exit code is under test.
  set +e
  TERM=xterm-256color /e2e/lib/pty-run --timeout 90 "${typing[@]}" \
    -- fluxion "$@" >"$E2E_OUT/$name.raw" 2>&1 </dev/null
  echo $? >"$E2E_OUT/$name.exit"
  set -e
  after_screen <"$E2E_OUT/$name.raw" >"$E2E_OUT/$name.out"
  sed 's/^/    /' "$E2E_OUT/$name.out"
}

exit_of() { cat "$E2E_OUT/$1.exit"; }
run_and_leave=(--once 'enter\s*run' '\r' --once 'to\s*leave' 'q')

# --- a second apply, through the interface ------------------------------------

on_tui converged "${run_and_leave[@]}" -- apply -c "$E2E_PROFILE"
equals "converged: exit code" "$(exit_of converged)" "0"
file_contains "$E2E_OUT/converged.out" '^Summary: 0 changed · 2 unchanged · 0 skipped · 0 failed$'
file_content "$HOME/tui-runs" $'ran\n'
# A clean run keeps the log path to itself.
file_lacks "$E2E_OUT/converged.out" '^Log: '

# --- a run that fails ---------------------------------------------------------
#
# The interface showed the failure and has closed, taking it along. What
# failed, the command, the end of its output and where the rest is have to be
# on the screen the user is left looking at.

on_tui failing "${run_and_leave[@]}" -- apply -c "$E2E_SCENARIO_DIR/failing.yaml"
equals "failing: exit code" "$(exit_of failing)" "5"
file_contains "$E2E_OUT/failing.out" '^Summary: 1 changed · 0 unchanged · 0 skipped · 1 failed$'
file_contains "$E2E_OUT/failing.out" '^Failed items:$'
file_contains "$E2E_OUT/failing.out" 'scripts/noisy-failure \(exit 7\)'
file_contains "$E2E_OUT/failing.out" '^ +\$ .*noise line'
file_contains "$E2E_OUT/failing.out" 'fatal: the disk is on fire'
file_contains "$E2E_OUT/failing.out" '^Failed phases: work$'
file_contains "$E2E_OUT/failing.out" '^Blocked phases: after$'
file_contains "$E2E_OUT/failing.out" "^Log: $runs/.*e2e-tui-failing.*\.log$"
log="$(sed -n 's/^Log: //p' "$E2E_OUT/failing.out")"
file_exists "$log"
file_contains "$log" 'noise line 1$'
path_absent "$HOME/after-ran"

# --- a checkpoint -------------------------------------------------------------

on_tui paused "${run_and_leave[@]}" -- apply -c "$E2E_SCENARIO_DIR/paused.yaml"
equals "paused: exit code" "$(exit_of paused)" "75"
# The instruction the checkpoint stopped the run to give. The interface
# showed it and is gone; resuming without it is resuming without logging out.
file_contains "$E2E_OUT/paused.out" 'Paused at relogin$'
file_contains "$E2E_OUT/paused.out" '^  Log out and back in, then run fluxion again\.$'
file_contains "$E2E_OUT/paused.out" '^Summary: 1 changed · 0 unchanged · 0 skipped · 0 failed · 1 paused$'
file_contains "$E2E_OUT/paused.out" "^Resume with: fluxion apply -c $E2E_SCENARIO_DIR/paused\.yaml$"
file_content "$HOME/paused-before" $'before\n'
path_absent "$HOME/paused-after"

on_tui resumed "${run_and_leave[@]}" -- apply -c "$E2E_SCENARIO_DIR/paused.yaml"
equals "resumed: exit code" "$(exit_of resumed)" "0"
file_content "$HOME/paused-before" $'before\n'
file_content "$HOME/paused-after" $'after\n'
file_lacks "$E2E_OUT/resumed.out" 'Resume with:'

# --- backing out of the selector ----------------------------------------------
#
# A decision, not a failure — and not a run: no log, no state, nothing done.

logs_before="$(run_logs)"
state="$(fluxion state path -c "$E2E_SCENARIO_DIR/untouched.yaml")"

on_tui backed-out --once 'enter\s*run' 'q' -- apply -c "$E2E_SCENARIO_DIR/untouched.yaml"
equals "backed out: exit code" "$(exit_of backed-out)" "0"
equals "backed out: no run log" "$(run_logs)" "$logs_before"
path_absent "$state"
path_absent "$HOME/tui-untouched"
file_lacks "$E2E_OUT/backed-out.out" 'Summary:'

# --- a dry run ----------------------------------------------------------------

on_tui preview "${run_and_leave[@]}" -- dry-run -c "$E2E_SCENARIO_DIR/untouched.yaml"
equals "dry run: exit code" "$(exit_of preview)" "0"
file_contains "$E2E_OUT/preview.out" '^Summary: 1 would run · 0 unchanged · 0 skipped · 0 failed$'
equals "dry run: no run log" "$(run_logs)" "$logs_before"
path_absent "$state"
path_absent "$HOME/tui-untouched"
