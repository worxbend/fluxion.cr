pkg_installed tree paru shellcheck-bin
symlink_to /usr/local/bin/lazygit "$HOME/.apps/lazygit/bin/lazygit"
file_owner /usr/local/bin/lazygit root:root
dir_exists /opt/e2e-workstation-script
dir_exists /opt/e2e-workstation
file_content /etc/e2e-workstation.conf $'managed=fluxion\n'

equals "the password was asked for exactly once" \
  "$(grep -c '\[sudo\] password for' "$E2E_OUT/apply.out")" "1"
output_lacks apply 'a password is required'
output_lacks apply "$E2E_SUDO_PASSWORD"

if [[ "$E2E_STAGE" == final ]]; then
  # A converged machine is not asked for a password to be told so: nothing
  # is left to do as root, the one-off command and the script included.
  output_lacks reapply '\[sudo\] password for'
  output_lacks reapply 'need(s)? root'
  exit 0
fi

# --- steps whose need for root no argv of Fluxion's shows ---------------------
#
# Each alone in a profile, with the credential dropped first: if Fluxion does
# not see that the step needs root it does not ask, and the step is left to
# fail — or to stop at a prompt of its own in the middle of the run.

typed() { # NAME PROFILE [PTY-RUN OPTIONS...] — an apply on a terminal, with no credential to start from
  local name=$1 profile=$2
  shift 2
  sudo -k
  set +e
  /e2e/lib/pty-run --timeout 120 "$@" \
    -- fluxion apply --no-tui -c "$E2E_SCENARIO_DIR/$profile" 2>&1 </dev/null | tr -d '\r' >"$E2E_OUT/$name.out"
  echo "${PIPESTATUS[0]}" >"$E2E_OUT/$name.exit"
  set -e
  sed 's/^/  | /' "$E2E_OUT/$name.out"
}
answering=(--on '\[sudo\] password for [^:]*: ' "$E2E_SUDO_PASSWORD\n")

as_root rm /usr/local/bin/lazygit
typed only-binaries only-binaries.yaml "${answering[@]}"
exit_is only-binaries 0
output_contains only-binaries '1 step needs root \(binaries\)'
equals "binstaller: the password was asked for exactly once" \
  "$(grep -c '\[sudo\] password for' "$E2E_OUT/only-binaries.out")" "1"
symlink_to /usr/local/bin/lazygit "$HOME/.apps/lazygit/bin/lazygit"

typed only-script only-script.yaml "${answering[@]}"
exit_is only-script 0
output_contains only-script '1 step needs root \(post-install\)'
equals "script: the password was asked for exactly once" \
  "$(grep -c '\[sudo\] password for' "$E2E_OUT/only-script.out")" "1"
dir_exists /opt/e2e-workstation-second

# --- a prompt Fluxion could not have seen coming -------------------------------
#
# The `sudo` here is put together at run time, so nothing asked up front. It
# asks by itself, from a process group that does not own the terminal, and the
# kernel stops it there: the prompt is on the screen and nothing is reading.
# That used to last until the item's timeout. Nobody types anything here; the
# run has to notice, end the command and say what happened.

SECONDS=0
typed hidden-sudo hidden-sudo.yaml
exit_is hidden-sudo 5
output_contains hidden-sudo 'stopped to read from the terminal'
output_contains hidden-sudo 'policy\.requireSudo: true'
cmd_ok "it was ended in seconds, not at its ten-minute timeout (${SECONDS}s)" test "$SECONDS" -lt 30
path_absent /opt/e2e-workstation-hidden
cmd_fails "nothing of it is left running" pgrep -f e2e-workstation-hidden

# The same without a terminal: there is no prompt to stop at, sudo fails with
# a line of its own, and the run has to add what that line does not say.
sudo -k
fluxion_run hidden-sudo-unattended apply --no-tui -c "$E2E_SCENARIO_DIR/hidden-sudo.yaml"
exit_is hidden-sudo-unattended 5
output_contains hidden-sudo-unattended 'sudo: a (terminal|password) is required'
output_contains hidden-sudo-unattended 'sudo wanted a password in sneaky/assembled-at-run-time'
output_contains hidden-sudo-unattended 'spec\.policy\.requireSudo: true'
path_absent /opt/e2e-workstation-hidden

# --- a command stopped on purpose is not one that wants the terminal ----------
#
# `kill -STOP` on a build, to give the machine a rest, leaves that process in
# the state a prompt nobody reads leaves a whole command in. The shell that
# started it runs on, which is how the two are told apart; it used to be
# ended two seconds in, "for asking for a password".

(
  for _ in $(seq 100); do
    pid="$(pgrep -f '^e2e-paused-build' | head -n 1 || true)"
    if [[ -n "$pid" ]]; then break; fi
    sleep 0.1
  done
  kill -STOP "$pid"
  sleep 4
  # Still stopped after four looks of the watch, and so not ended by it.
  awk '{print $3}' "/proc/$pid/stat" >"$E2E_OUT/paused.state"
  kill -CONT "$pid"
) &
typed paused paused.yaml
wait
equals "the build was really stopped, and for seconds" "$(cat "$E2E_OUT/paused.state")" "T"
exit_is paused 0
output_lacks paused 'stopped to read from the terminal'
file_exists "$HOME/e2e-workstation-resumed"
