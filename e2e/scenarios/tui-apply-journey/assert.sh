# tui NAME KEYS... -- ARGS: `fluxion ARGS` on a terminal of its own. KEYS are
# pty-run rules; the password is typed whenever sudo asks, and `q` once the
# run view says the run is over. What the terminal showed is kept twice: as
# it came (NAME.raw) and as a person would read it (NAME.out), because the
# lines left on the ordinary screen are styled and end in \r\n.
tui() {
  local name=$1 code=0 keys=()
  shift
  while [[ "$1" != -- ]]; do
    keys+=("$1")
    shift
  done
  shift
  TERM=xterm-256color /e2e/lib/pty-run --timeout 120 "${keys[@]}" \
    --on '\[sudo\] password for [^:]*: ' "$E2E_SUDO_PASSWORD\n" \
    --once 'to\s*leave' 'q' \
    -- fluxion "$@" >"$E2E_OUT/$name.raw" 2>&1 </dev/null || code=$?
  echo "$code" >"$E2E_OUT/$name.exit"
  sed -E 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\x1b[=>78]//g; s/\r//g' "$E2E_OUT/$name.raw" >"$E2E_OUT/$name.out"
  # The screens (NAME-view), and what is left once they have closed
  # (NAME-after).
  sed '/^Summary:/,$d' "$E2E_OUT/$name.out" >"$E2E_OUT/$name-view.out"
  sed -n '/^Summary:/,$p' "$E2E_OUT/$name.out" | tee "$E2E_OUT/$name-after.out" | sed 's/^/  | /'
}

prompts() { grep -a -c '\[sudo\] password for' "$E2E_OUT/$1.out" || true; }

# --- first apply: selector, password, run view, checkpoint -------------------

tui first --once 'enter\s*run' '\r' -- apply -c "$E2E_PROFILE"

# 75: stopped at the checkpoint, nothing wrong.
exit_is first 75
output_contains first-view '6\s*steps\s*·\s*6\s*items\s*selected'
equals "first: the password was asked for exactly once" "$(prompts first)" "1"
output_contains first '1 step needs root \(root-directory\)'
output_lacks first "$E2E_SUDO_PASSWORD"
dir_exists /opt/e2e-tui-journey
file_owner /opt/e2e-tui-journey root:root
file_content "$HOME/e2e-tui-note.conf" $'furnished=yes\n'
path_absent "$HOME/e2e-tui-never"
path_absent "$HOME/e2e-tui-furnished.log"
path_absent "$HOME/e2e-tui-wrapped.log"

# The run view counts in the words the closing line uses. It said "2 ok",
# and "1 skipped" for an item that was found in place.
output_contains first-view 'changed.*unchanged.*skipped.*failed'

# The alternate screen took the run with it. What a checkpoint asks of the
# reader has to be on the ordinary screen, with the log and the way back in.
output_contains first-after '^Summary: 2 changed · 0 unchanged · 1 skipped · 0 failed · 1 paused$'
output_contains first-after 'Paused at relogin'
output_contains first-after 'Groups changed\. Log out and back in\.'
output_contains first-after 'Close every terminal of this session'
output_contains first-after 'Log in again and run the command below'
output_contains first-after '^Log: /home/tester/\.local/state/fluxion/runs/.+\.log$'
output_contains first-after "^Resume with: fluxion apply -c $E2E_PROFILE\$"
log="$(sed -n 's/^Log: //p' "$E2E_OUT/first-after.out")"
file_exists "$log"
cmd_ok "first: the log holds the run" grep -q 'opt-dir' "$log"

# --- second apply: past the checkpoint, nothing done twice -------------------

tui second --once 'enter\s*run' '\r' -- apply -c "$E2E_PROFILE"

exit_is second 0
# The selector offers what the first run left behind.
output_contains second 'saved\s*state'
# Nothing is left to do as root, so nothing is asked.
equals "second: no password" "$(prompts second)" "0"
output_lacks second 'needs root'
file_content "$HOME/e2e-tui-furnished.log" $'furnished\n'
file_content "$HOME/e2e-tui-wrapped.log" $'wrapped\n'
output_contains second-after '^Summary: 2 changed · 3 unchanged · 1 skipped · 0 failed$'
output_lacks second-after 'Resume with'
output_lacks second-after 'Paused'

# --- --phase: the selector offers what the flag left in ----------------------

tui one-phase --once 'enter\s*run' '\r' -- apply -c "$E2E_PROFILE" --phase wrapping-up

exit_is one-phase 0
# It listed the whole profile, everything ticked, and then ran one phase of it.
output_contains one-phase-view '1\s*step\s*·\s*1\s*item\s*selected'
output_lacks one-phase-view 'groundwork'
output_lacks one-phase-view 'furnishing'
output_contains one-phase-after '^Summary: 0 changed · 1 unchanged · 0 skipped · 0 failed$'

# --from-phase, and the phase it names then deselected (`x` on the first
# row): the run is what is still ticked. It died on "Unknown phase".
tui from-phase --once 'enter\s*run' 'x\r' -- apply -c "$E2E_PROFILE" --from-phase furnishing

exit_is from-phase 0
output_lacks from-phase-view 'groundwork'
output_lacks from-phase 'Unknown phase'
output_contains from-phase-after '^Summary: 0 changed · 1 unchanged · 0 skipped · 0 failed$'
file_content "$HOME/e2e-tui-furnished.log" $'furnished\n'
file_content "$HOME/e2e-tui-wrapped.log" $'wrapped\n'
