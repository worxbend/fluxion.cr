# Assertion helpers, sourced before a scenario's assert.sh and setup.sh.
# shellcheck shell=bash
#
# Each helper prints `ok - ...` or `not ok - ...` and carries on, so one run
# reports every post-condition that does not hold. The script exits non-zero
# at the end if any failed. A plain command that fails still aborts the
# script at once (it runs under `set -euo pipefail`) — use that for
# preconditions, and the helpers for the things being tested.
#
# Available to the script:
#   E2E_STAGE         setup | apply | final
#   E2E_OUT           where the stage logs are: apply.out, dry-run.out, ...
#   E2E_SCENARIO_DIR  the scenario's own directory (also the cwd)
#   E2E_PROFILE       the profile being applied
#   E2E_STATE_DIR     ~/.local/share/fluxion
#   E2E_SUDO_PASSWORD the test user's password, for SUDO=password scenarios
#
# Root: `as_root CMD...`, which works whatever SUDO mode the scenario is in.
# A bare `sudo` works only in the default, passwordless mode.

# shellcheck source=e2e/lib/root.sh
source /e2e/lib/root.sh

_e2e_failures=0

_e2e_finish() {
  local code=$?
  if ((code == 0 && _e2e_failures > 0)); then
    echo "# $_e2e_failures assertion(s) failed"
    exit 1
  fi
  exit "$code"
}
trap _e2e_finish EXIT

ok() { echo "ok - $*"; }

fail() {
  echo "not ok - $*"
  _e2e_failures=$((_e2e_failures + 1))
}

# pkg_installed NAME...
pkg_installed() {
  local name
  for name in "$@"; do
    if pacman -Q "$name" >/dev/null 2>&1; then ok "package $name installed"; else fail "package $name is not installed"; fi
  done
}

# pkg_absent NAME...
pkg_absent() {
  local name
  for name in "$@"; do
    if pacman -Q "$name" >/dev/null 2>&1; then fail "package $name is installed"; else ok "package $name absent"; fi
  done
}

file_exists() {
  if as_root test -f "$1"; then ok "file $1 exists"; else fail "file $1 does not exist"; fi
}

dir_exists() {
  if as_root test -d "$1"; then ok "directory $1 exists"; else fail "directory $1 does not exist"; fi
}

path_absent() {
  if as_root test -e "$1" || as_root test -L "$1"; then fail "$1 exists"; else ok "$1 absent"; fi
}

# file_content PATH EXPECTED — the whole file, byte for byte.
file_content() {
  local actual
  if ! actual="$(as_root cat "$1" 2>/dev/null && echo x)"; then
    fail "file $1 cannot be read"
    return
  fi
  if [[ "${actual%x}" == "$2" ]]; then
    ok "file $1 has the expected content"
  else
    fail "file $1 content differs: expected $(printf '%q' "$2"), got $(printf '%q' "${actual%x}")"
  fi
}

# file_contains PATH EXTENDED-REGEX
file_contains() {
  if as_root grep -Eq -- "$2" "$1" 2>/dev/null; then ok "file $1 matches /$2/"; else fail "file $1 does not match /$2/"; fi
}

file_lacks() {
  if as_root grep -Eq -- "$2" "$1" 2>/dev/null; then fail "file $1 matches /$2/"; else ok "file $1 does not match /$2/"; fi
}

# file_mode PATH OCTAL — `file_mode /etc/x.conf 644`; leading zeros ignored.
file_mode() {
  local actual want
  actual="$(as_root stat -c '%a' "$1" 2>/dev/null || echo missing)"
  want="$2"
  while [[ "$want" == 0?* ]]; do want="${want#0}"; done
  if [[ "$actual" == "$want" ]]; then ok "$1 has mode $want"; else fail "$1 has mode $actual, expected $want"; fi
}

# file_owner PATH USER:GROUP
file_owner() {
  local actual
  actual="$(as_root stat -c '%U:%G' "$1" 2>/dev/null || echo missing)"
  if [[ "$actual" == "$2" ]]; then ok "$1 is owned by $2"; else fail "$1 is owned by $actual, expected $2"; fi
}

# symlink_to PATH TARGET
symlink_to() {
  local actual
  actual="$(readlink "$1" 2>/dev/null || echo "not a symlink")"
  if [[ "$actual" == "$2" ]]; then ok "$1 -> $2"; else fail "$1 -> $actual, expected $2"; fi
}

# cmd_ok DESCRIPTION COMMAND...   /   cmd_fails DESCRIPTION COMMAND...
cmd_ok() {
  local description=$1
  shift
  if "$@" >/dev/null 2>&1; then ok "$description"; else fail "$description (exit $?: $*)"; fi
}

cmd_fails() {
  local description=$1
  shift
  if "$@" >/dev/null 2>&1; then fail "$description (succeeded: $*)"; else ok "$description"; fi
}

# equals DESCRIPTION ACTUAL EXPECTED
equals() {
  if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1: got $(printf '%q' "$2"), expected $(printf '%q' "$3")"; fi
}

# output_contains STAGE EXTENDED-REGEX — STAGE is validate, dry-run, apply,
# reapply, status or diff.
output_contains() {
  if grep -Eq -- "$2" "$E2E_OUT/$1.out" 2>/dev/null; then ok "$1 output matches /$2/"; else fail "$1 output does not match /$2/"; fi
}

output_lacks() {
  if grep -Eq -- "$2" "$E2E_OUT/$1.out" 2>/dev/null; then fail "$1 output matches /$2/"; else ok "$1 output does not match /$2/"; fi
}

# state_has ITEM-KEY [PROFILE-NAME] — recorded as done in Fluxion's state.
# State is one file per profile, named for its `metadata.name`; without a
# name every state file is searched, which is right for the usual scenario
# that applies one profile.
_e2e_state_records() {
  local key=$1 name=${2:-} file
  for file in "$E2E_STATE_DIR"/${name:-*}.state.json; do
    [[ -f "$file" ]] || continue
    jq -e --arg key "$key" '.items | any(.itemKey == $key)' "$file" >/dev/null 2>&1 && return 0
  done
  return 1
}

state_has() {
  if _e2e_state_records "$@"; then ok "state records $1"; else fail "state does not record $1"; fi
}

state_lacks() {
  if _e2e_state_records "$@"; then fail "state records $1"; else ok "state does not record $1"; fi
}

# unit_enabled UNIT / unit_active UNIT — systemd mode only.
unit_enabled() {
  local actual
  actual="$(systemctl is-enabled "$1" 2>&1 || true)"
  if [[ "$actual" == enabled ]]; then ok "unit $1 enabled"; else fail "unit $1 is $actual, expected enabled"; fi
}

unit_active() {
  local actual
  actual="$(systemctl is-active "$1" 2>&1 || true)"
  if [[ "$actual" == active ]]; then ok "unit $1 active"; else fail "unit $1 is $actual, expected active"; fi
}

# fluxion_run NAME ARGS... — an extra Fluxion run of the scenario's own, for
# the flows the fixed stages do not cover (drift, resume, a second profile).
# Output goes to $E2E_OUT/NAME.out and the exit code to NAME.exit, so
# `output_contains NAME …` and `exit_is NAME …` work on it like on a stage.
# Never fails the script by itself: the exit code is something to assert on.
fluxion_run() {
  local name=$1 code=0
  shift
  echo "\$ fluxion $*"
  fluxion "$@" >"$E2E_OUT/$name.out" 2>&1 </dev/null || code=$?
  echo "$code" >"$E2E_OUT/$name.exit"
  sed 's/^/  | /' "$E2E_OUT/$name.out"
}

# exit_is NAME CODE — the exit code of a stage or of a `fluxion_run`.
exit_is() {
  local actual
  actual="$(cat "$E2E_OUT/$1.exit" 2>/dev/null || echo "none")"
  if [[ "$actual" == "$2" ]]; then ok "$1 exited $2"; else fail "$1 exited $actual, expected $2"; fi
}

# executed_is NAME COUNT — how many items a run executed, from the `N changed`
# of its closing `Summary:` line. Zero is what a converged host looks like.
executed_is() {
  local actual
  actual="$(grep -E '^Summary: ' "$E2E_OUT/$1.out" | tail -n1 | grep -Eo '[0-9]+ changed' | grep -Eo '^[0-9]+' || echo "?")"
  if [[ "$actual" == "$2" ]]; then ok "$1 executed $2 items"; else fail "$1 executed $actual items, expected $2"; fi
}
