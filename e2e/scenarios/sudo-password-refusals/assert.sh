# Runs once, after the apply the runner made with no terminal and no askpass.

# nothing_changed WHAT — no step ran, privileged or not, and no state was kept.
nothing_changed() {
  path_absent "$HOME/e2e-user-marker"
  pkg_absent tree lsof
  path_absent /etc/e2e-sudo-refusals.conf
  path_absent "$E2E_STATE_DIR"
  cmd_fails "$1: no sudo credential was left behind" sudo -n true
}

# on_terminal NAME [PTY-RUN OPTIONS...] — an apply on a terminal of its own.
# The transcript goes to $E2E_OUT/NAME.out, the exit code to NAME.exit.
on_terminal() {
  local name=$1
  shift
  # Fluxion is expected to fail here; the exit code is what is being tested.
  set +e
  /e2e/lib/pty-run --timeout 120 "$@" -- fluxion apply --no-tui -c "$E2E_PROFILE" \
    </dev/null 2>&1 | tr -d '\r' >"$E2E_OUT/$name.out"
  echo "${PIPESTATUS[0]}" >"$E2E_OUT/$name.exit"
  set -e
  sed 's/^/    /' "$E2E_OUT/$name.out"
}

prompts() { grep -c '\[sudo\] password for' "$E2E_OUT/$1.out" || true; }

# --- no terminal, no askpass: the runner's own apply -------------------------

nothing_changed "no terminal"
# One refusal for the run, not one `sudo: a password is required` per item.
output_lacks apply 'a password is required'
output_lacks apply 'touch-marker|Summary:'

# The read-only commands never go near sudo, whatever the profile needs.
cmd_ok "plan does not ask for root" fluxion plan -c "$E2E_PROFILE"
cmd_ok "status does not ask for root" fluxion status -c "$E2E_PROFILE"
cmd_ok "diff does not ask for root" fluxion diff -c "$E2E_PROFILE"
cmd_ok "apply --dry-run does not ask for root" fluxion apply --dry-run -c "$E2E_PROFILE"
output_lacks dry-run '\[sudo\]|password for'

doctor="$(fluxion doctor -c "$E2E_PROFILE" 2>&1 || true)"
if grep -Eq 'warn.*sudo.*needs a password, and there is no terminal' <<<"$doctor"; then
  ok "doctor says an apply here cannot get root"
else
  fail "doctor does not report sudo readiness: $doctor"
fi

# --- a wrong password, three times --------------------------------------------

on_terminal wrong-password --on 'password for [^:]*: ' 'not-the-password\n'
equals "wrong password: exit code" "$(cat "$E2E_OUT/wrong-password.exit")" "77"
equals "wrong password: sudo asked its three times" "$(prompts wrong-password)" "3"
file_contains "$E2E_OUT/wrong-password.out" 'sudo did not accept the password. Nothing was changed'
nothing_changed "wrong password"

# --- a wrong password behind the selector -------------------------------------
#
# In the TUI the password is asked for after the selector, so the refusal
# comes from inside the interface. It has to end the same way: the refusal's
# own exit code, nothing changed — and no run log, which would be a header
# describing a run that never started.

run_logs() { find "$HOME/.local/state/fluxion/runs" -type f 2>/dev/null | wc -l; }

equals "no refused run has left a log so far" "$(run_logs)" "0"
set +e
TERM=xterm-256color /e2e/lib/pty-run --timeout 120 \
  --once 'enter\s*run' '\r' \
  --on 'password for [^:]*: ' 'not-the-password\n' \
  -- fluxion apply -c "$E2E_PROFILE" >"$E2E_OUT/tui-wrong-password.out" 2>&1 </dev/null
tui_exit=$?
set -e
equals "tui, wrong password: exit code" "$tui_exit" "77"
cmd_ok "tui, wrong password: says so on the ordinary screen" \
  grep -a -q 'sudo did not accept the password. Nothing was changed' "$E2E_OUT/tui-wrong-password.out"
nothing_changed "tui, wrong password"
equals "tui, wrong password: no log of a run that never started" "$(run_logs)" "0"

# --- Ctrl-C at the prompt -----------------------------------------------------

on_terminal ctrl-c --once 'password for [^:]*: ' '\x03'
equals "ctrl-c at the prompt: exit code" "$(cat "$E2E_OUT/ctrl-c.exit")" "130"
file_contains "$E2E_OUT/ctrl-c.out" 'Cancelled at the password prompt. Nothing was changed'
nothing_changed "ctrl-c"

# --- sudoers that keeps no credential -----------------------------------------

echo 'Defaults timestamp_timeout=0' | as_root tee /etc/sudoers.d/20-scenario >/dev/null
on_terminal no-cache --on 'password for [^:]*: ' "$E2E_SUDO_PASSWORD\n"
equals "timestamp_timeout=0: exit code" "$(cat "$E2E_OUT/no-cache.exit")" "77"
equals "timestamp_timeout=0: asked once, not once per step" "$(prompts no-cache)" "1"
file_contains "$E2E_OUT/no-cache.out" 'does not cache it .*timestamp_timeout=0'
nothing_changed "timestamp_timeout=0"
as_root rm /etc/sudoers.d/20-scenario

# --- askpass with the wrong answer, still no terminal -------------------------

printf '#!/bin/sh\necho not-the-password\n' >"$HOME/askpass-wrong"
# shellcheck disable=SC2016  # $HOME is for the helper to expand, not for this script
printf '#!/bin/sh\necho asked >>"$HOME/askpass.log"\necho %s\n' "$E2E_SUDO_PASSWORD" >"$HOME/askpass-right"
chmod 0700 "$HOME/askpass-wrong" "$HOME/askpass-right"

code=0
SUDO_ASKPASS="$HOME/askpass-wrong" fluxion apply -c "$E2E_PROFILE" \
  >"$E2E_OUT/askpass-wrong.out" 2>&1 </dev/null || code=$?
equals "wrong askpass: exit code" "$code" "77"
nothing_changed "wrong askpass"

# --- askpass with the right one: the whole run, no terminal -------------------

code=0
SUDO_ASKPASS="$HOME/askpass-right" fluxion apply -c "$E2E_PROFILE" \
  >"$E2E_OUT/askpass-right.out" 2>&1 </dev/null || code=$?
sed 's/^/    /' "$E2E_OUT/askpass-right.out"
equals "askpass: exit code" "$code" "0"
equals "askpass: the helper was asked once for the whole run" "$(wc -l <"$HOME/askpass.log")" "1"
file_exists "$HOME/e2e-user-marker"
pkg_installed tree lsof
file_content /etc/e2e-sudo-refusals.conf $'written=as-root\n'
file_owner /etc/e2e-sudo-refusals.conf root:root
