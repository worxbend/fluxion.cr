#!/usr/bin/env bash
# Runs one scenario. Executed INSIDE a fresh container, as the unprivileged
# test user, by e2e/run.sh — never on a host.
#
#   scenario.sh NAME
#
# Every observation is a named check written to /e2e-out/checks.tsv. A failed
# check does not stop the run: the remaining stages still execute, so one
# scenario reports everything that is wrong with it rather than the first
# thing. The verdict is written to /e2e-out/result.
#
# Stages, in order (STAGES in scenario.conf selects a subset):
#
#   validate  fluxion validate
#   dry-run   fluxion dry-run, with the host snapshotted before and after
#   apply     fluxion apply
#   assert    assert.sh                                  (E2E_STAGE=apply)
#   reapply   fluxion apply again; nothing may execute and the host must
#             not change
#   drift     fluxion status / diff; nothing missing, nothing drifted,
#             then assert.sh once more                   (E2E_STAGE=final)
#   transcript  the commands listed in the scenario's `transcript` file, each
#             with the exit code and output it must produce
set -uo pipefail

NAME="${1:?scenario name}"
REPO=/repo
SCENARIO_DIR="$REPO/e2e/scenarios/$NAME"
OUT=/e2e-out
STATE_DIR="$HOME/.local/share/fluxion"

# shellcheck source=e2e/lib/root.sh
source /e2e/lib/root.sh

export NO_COLOR=1
export E2E_OUT="$OUT" E2E_SCENARIO_DIR="$SCENARIO_DIR" E2E_STATE_DIR="$STATE_DIR"

# --- scenario.conf, with its defaults ----------------------------------------

# shellcheck disable=SC2034  # read by e2e/run.sh on the host
MODE=plain
# shellcheck disable=SC2034
TIMEOUT=900
# shellcheck disable=SC2034  # read by e2e/run.sh on the host
SUDO=nopasswd
PROFILE=profile.yaml
# shellcheck disable=SC2034  # read by e2e/run.sh on the host
HEAVY=0
STAGES=""
APPLY_ARGS=""
# 1 runs every apply on a terminal of its own and types the test user's
# password whenever sudo asks for it there.
APPLY_TTY=0
EXPECT_VALIDATE_EXIT=0
EXPECT_DRYRUN_EXIT=0
EXPECT_APPLY_EXIT=0
EXPECT_REAPPLY_EXIT=""
EXPECT_VALIDATE_OUTPUT=""
EXPECT_DRYRUN_OUTPUT=""
EXPECT_APPLY_OUTPUT=""
EXPECT_REAPPLY_OUTPUT=""
# Items a second apply is still allowed to execute. Zero unless the profile
# holds something that runs every time by design: an `assert` step, a
# `system-update`.
EXPECT_REAPPLY_EXECUTED=""
# The old name, from when convergence was behind `--skip-already-installed`
# and had a stage of its own. Still read so a scenario written then keeps its
# meaning.
EXPECT_SKIP_EXECUTED=""
# Items `status` may report as unknown: a probe that exists and cannot answer.
# An item with no probe at all is not one — it is reported from state.
EXPECT_STATUS_UNKNOWN=0
EXPECT_STATUS_MISSING=0
EXPECT_STATUS_STATE_ONLY=0
EXPECT_STATUS_VERSION_DRIFT=0
WATCH=()
SNAPSHOT_EXCLUDE=()
KNOWN_BUGS=()

if [[ -f "$SCENARIO_DIR/scenario.conf" ]]; then
  # shellcheck disable=SC1091
  source "$SCENARIO_DIR/scenario.conf"
fi

if [[ -z "$STAGES" ]]; then
  # -e, not -f: PROFILE may be a directory, read as one composed profile.
  if [[ ! -e "$SCENARIO_DIR/$PROFILE" && "$PROFILE" != /* ]]; then
    # No profile of its own: the scenario is a transcript and nothing else.
    STAGES="transcript"
  elif [[ "$EXPECT_VALIDATE_EXIT" != 0 ]]; then
    STAGES="validate"
  elif [[ "$EXPECT_APPLY_EXIT" != 0 ]]; then
    # A run that is meant to fail has no converged state to re-apply or to
    # compare against; name the later stages explicitly to opt back in.
    STAGES="validate dry-run apply assert"
  else
    STAGES="validate dry-run apply assert reapply drift"
  fi
  # A transcript beside a profile runs after the fixed pipeline.
  if [[ -f "$SCENARIO_DIR/transcript" && " $STAGES " != *" transcript "* ]]; then
    STAGES="$STAGES transcript"
  fi
fi
: "${EXPECT_REAPPLY_EXIT:=$EXPECT_APPLY_EXIT}"
: "${EXPECT_REAPPLY_EXECUTED:=${EXPECT_SKIP_EXECUTED:-0}}"

case "$PROFILE" in
  /*) ;;
  *) PROFILE="$SCENARIO_DIR/$PROFILE" ;;
esac
export E2E_PROFILE="$PROFILE"

mkdir -p "$OUT"
: >"$OUT/checks.tsv"

# --- reporting ---------------------------------------------------------------

log() { printf '%s\n' "$*"; }

# check ID pass|fail MESSAGE
check() {
  printf '%s\t%s\t%s\n' "$2" "$1" "$3" >>"$OUT/checks.tsv"
  if [[ "$2" == pass ]]; then
    log "  ok    $1"
  else
    log "  FAIL  $1: $3"
  fi
}

has_stage() { [[ " $STAGES " == *" $1 "* ]]; }

# --- running fluxion ---------------------------------------------------------

# run_fluxion STAGE ARGS... — output to $OUT/STAGE.out, exit code to .exit.
# Run from the profile's own directory with stdin closed, which is how an
# unattended bootstrap runs it.
run_fluxion() {
  local stage=$1
  shift
  log "\$ fluxion $*"
  (cd "$(dirname "$PROFILE")" && exec fluxion "$@") >"$OUT/$stage.out" 2>&1 </dev/null
  local code=$?
  echo "$code" >"$OUT/$stage.exit"
  sed 's/^/    | /' "$OUT/$stage.out"
  return 0
}

# run_apply STAGE ARGS... — an apply, with or without a terminal.
#
# With APPLY_TTY=1 Fluxion gets a terminal of its own, the way it has one at a
# desk, and sudo's password prompt on it is answered. The transcript is what
# the terminal showed, prompt included, with the carriage returns a terminal
# adds taken out so the expectations can anchor on line ends.
run_apply() {
  if [[ "$APPLY_TTY" != 1 ]]; then
    run_fluxion "$@"
    return 0
  fi

  local stage=$1
  shift
  log "\$ fluxion $*   (on a terminal)"
  (cd "$(dirname "$PROFILE")" && exec /e2e/lib/pty-run --timeout "${TIMEOUT:-900}" \
    --on '\[sudo\] password for [^:]*: ' "$E2E_SUDO_PASSWORD\n" -- fluxion "$@") 2>&1 </dev/null |
    tr -d '\r' >"$OUT/$stage.out"
  echo "${PIPESTATUS[0]}" >"$OUT/$stage.exit"
  sed 's/^/    | /' "$OUT/$stage.out"
  return 0
}

expect_exit() {
  local stage=$1 expected=$2 actual
  actual="$(cat "$OUT/$stage.exit")"
  if [[ "$actual" == "$expected" ]]; then
    check "$stage:exit" pass ""
  else
    check "$stage:exit" fail "exit $actual, expected $expected (see $stage.out)"
  fi
}

# Every non-empty line of PATTERNS is an extended regex the output must match.
expect_output() {
  local stage=$1 patterns=$2 pattern missing=()
  [[ -z "$patterns" ]] && return 0
  while IFS= read -r pattern; do
    [[ -z "$pattern" ]] && continue
    grep -Eq -- "$pattern" "$OUT/$stage.out" || missing+=("$pattern")
  done <<<"$patterns"
  if ((${#missing[@]} == 0)); then
    check "$stage:output" pass ""
  else
    check "$stage:output" fail "no line of $stage.out matches: ${missing[*]}"
  fi
}

# The reporter's closing line: "Summary: 3 changed · 2 unchanged · 0 failed".
# LABEL is an extended regex, so a caller can accept an older spelling too.
summary_count() {
  local stage=$1 label=$2
  grep -E '^Summary: ' "$OUT/$stage.out" | tail -n1 |
    grep -Eo "[0-9]+ ($label)\b" | grep -Eo '^[0-9]+' || echo "?"
}

# --- snapshots ---------------------------------------------------------------

# snapshot NAME — what the host looks like right now:
#
#   packages   pacman -Q, names and versions
#   pacman     package transactions pacman has logged so far
#   tree       every entry under the watched paths: type, mode, owner, size,
#              mtime, link target — so a file rewritten with identical bytes
#              still shows
#   sums       sha256 of every regular file under them
#   state      Fluxion's own state directory, the same two ways
#
# Read as root, because half of /etc is not ours to read. The state directory
# is kept apart from the tree: a real apply is supposed to write it, a dry
# run is not.
snapshot() {
  local dir="$OUT/snap/$1"
  mkdir -p "$dir"

  local paths=() path
  for path in /etc /usr/local /opt "$HOME" "${WATCH[@]}"; do
    [[ -e "$path" ]] && paths+=("$path")
  done

  # Fluxion's run logs are left out with its state: every apply writes one,
  # which is the point of them, not a change to the machine.
  local prune=(-path "$STATE_DIR" -prune -o -path "$HOME/.local/state/fluxion" -prune)
  for path in "${SNAPSHOT_EXCLUDE[@]}"; do
    prune+=(-o -path "$path" -prune)
  done

  pacman -Q >"$dir/packages" 2>/dev/null
  grep -E '\[ALPM\] (installed|reinstalled|upgraded|downgraded|removed) ' \
    /var/log/pacman.log >"$dir/pacman" 2>/dev/null

  as_root find "${paths[@]}" -xdev \( "${prune[@]}" \) -o \
    -printf '%y %m %u:%g %s %T@ %p -> %l\n' 2>/dev/null | LC_ALL=C sort >"$dir/tree"
  # shellcheck disable=SC2024  # the output file is ours; only the reads need root
  as_root find "${paths[@]}" -xdev \( "${prune[@]}" \) -o -type f -print0 2>/dev/null |
    LC_ALL=C sort -z | as_root xargs -0 -r sha256sum 2>/dev/null >"$dir/sums"

  if [[ -e "$STATE_DIR" ]]; then
    find "$STATE_DIR" -printf '%y %m %s %T@ %p\n' | LC_ALL=C sort >"$dir/state"
    find "$STATE_DIR" -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum >>"$dir/state"
  else
    echo "absent" >"$dir/state"
  fi
}

# compare_snapshots CHECK-PREFIX BEFORE AFTER PARTS...
# One check per part, named PREFIX:PART-unchanged, with the diff kept in
# $OUT/snap/BEFORE..AFTER.PART.diff.
compare_snapshots() {
  local prefix=$1 before=$2 after=$3 part diff
  shift 3
  for part in "$@"; do
    diff="$OUT/snap/$before..$after.$part.diff"
    if cmp -s "$OUT/snap/$before/$part" "$OUT/snap/$after/$part"; then
      check "$prefix:$part-unchanged" pass ""
    else
      diff -u "$OUT/snap/$before/$part" "$OUT/snap/$after/$part" >"$diff" 2>&1 || true
      check "$prefix:$part-unchanged" fail \
        "$(grep -c '^[+-][^+-]' "$diff") changed lines (see snap/$(basename "$diff")): $(grep '^[+-][^+-]' "$diff" | head -n3 | tr '\n' ' ')"
    fi
  done
}

# --- transcript --------------------------------------------------------------
#
# A `transcript` file is a list of commands and what each must do — the
# declarative way to test a command that is not part of the fixed pipeline:
#
#   @ NAME            names the next command; its checks are transcript:NAME:*
#   $ COMMAND         a bash command line, run in $HOME/work with stdin closed.
#                     $S is the scenario directory.
#   = N               the exit code it must return (default 0)
#   ~ REGEX           some line of its output must match (extended regex)
#   !~ REGEX          no line of its output may match
#   % unchanged PARTS the host snapshot parts (packages pacman tree sums state)
#                     that must be identical before and after it
#
# Blank lines and lines starting with `#` are ignored. Output is kept in
# t-NAME.out. A command with no `@` before it is named step-N.

TRANSCRIPT_DIR="$HOME/work"
t_index=0
t_name="" t_command="" t_exit=0 t_unchanged=""
t_match=() t_reject=()

transcript_reset() {
  t_name="" t_command="" t_exit=0 t_unchanged=""
  t_match=() t_reject=()
}

# Runs the command gathered so far, if there is one, and records its checks.
transcript_flush() {
  [[ -z "$t_command" ]] && return 0
  t_index=$((t_index + 1))
  local name="${t_name:-step-$t_index}" id file code pattern missing=() present=()
  id="transcript:$name"
  file="$OUT/t-$name.out"

  log "\$ $t_command"
  [[ -n "$t_unchanged" ]] && snapshot "before-t-$name"
  (cd "$TRANSCRIPT_DIR" && S="$SCENARIO_DIR" exec bash -c "$t_command") >"$file" 2>&1 </dev/null
  code=$?
  [[ -n "$t_unchanged" ]] && snapshot "after-t-$name"
  sed 's/^/    | /' "$file"

  if [[ "$code" == "$t_exit" ]]; then
    check "$id:exit" pass ""
  else
    check "$id:exit" fail "exit $code, expected $t_exit (see t-$name.out)"
  fi

  for pattern in "${t_match[@]}"; do
    grep -Eq -- "$pattern" "$file" || missing+=("$pattern")
  done
  for pattern in "${t_reject[@]}"; do
    grep -Eq -- "$pattern" "$file" && present+=("$pattern")
  done
  if ((${#t_match[@]} + ${#t_reject[@]} > 0)); then
    if ((${#missing[@]} + ${#present[@]} == 0)); then
      check "$id:output" pass ""
    else
      check "$id:output" fail "no line matches: ${missing[*]:-(none)}; a line matches: ${present[*]:-(none)} (see t-$name.out)"
    fi
  fi

  if [[ -n "$t_unchanged" ]]; then
    # shellcheck disable=SC2086
    compare_snapshots "$id" "before-t-$name" "after-t-$name" $t_unchanged
  fi
  transcript_reset
}

run_transcript() {
  local file=$1 line
  mkdir -p "$TRANSCRIPT_DIR"
  transcript_reset
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      '' | '#'*) ;;
      '@ '*) transcript_flush; t_name="${line#@ }" ;;
      '$ '*) [[ -n "$t_command" ]] && transcript_flush; t_command="${line#\$ }" ;;
      '= '*) t_exit="${line#= }" ;;
      '~ '*) t_match+=("${line#\~ }") ;;
      '!~ '*) t_reject+=("${line#!\~ }") ;;
      '% unchanged '*) t_unchanged="${line#% unchanged }" ;;
      *) check "transcript:syntax" fail "cannot read transcript line: $line" ;;
    esac
  done <"$file"
  transcript_flush
}

# --- hooks -------------------------------------------------------------------

run_hook() {
  local file=$1 stage=$2
  E2E_STAGE="$stage" bash -c '
    set -euo pipefail
    source /e2e/lib/assert.sh
    cd "$E2E_SCENARIO_DIR"
    source "$1"
  ' hook "$SCENARIO_DIR/$file" >"$OUT/$file.$stage.out" 2>&1
  local code=$?
  sed 's/^/    | /' "$OUT/$file.$stage.out"
  return $code
}

run_assertions() {
  local stage=$1
  [[ -f "$SCENARIO_DIR/assert.sh" ]] || return 0
  log "\$ assert.sh ($stage)"
  if run_hook assert.sh "$stage"; then
    check "assert:$stage" pass ""
  else
    check "assert:$stage" fail "$(grep -E '^not ok' "$OUT/assert.sh.$stage.out" | head -n5 | tr '\n' ' ')(see assert.sh.$stage.out)"
  fi
}

# --- stages ------------------------------------------------------------------

log "scenario: $NAME"
log "profile:  $PROFILE"
log "stages:   $STAGES"
log "host:     $(. /etc/os-release && echo "$PRETTY_NAME") as $(id -un), $(fluxion --version 2>&1)"
log ""

if [[ -f "$SCENARIO_DIR/setup.sh" ]]; then
  log "== setup"
  if run_hook setup.sh setup; then
    check "setup:exit" pass ""
  else
    check "setup:exit" fail "setup.sh failed (see setup.sh.setup.out)"
  fi
fi

if has_stage validate; then
  log "== validate"
  run_fluxion validate validate -c "$PROFILE"
  expect_exit validate "$EXPECT_VALIDATE_EXIT"
  expect_output validate "$EXPECT_VALIDATE_OUTPUT"
fi

if has_stage dry-run; then
  log "== dry-run"
  snapshot before-dry-run
  run_fluxion dry-run dry-run -c "$PROFILE"
  snapshot after-dry-run
  expect_exit dry-run "$EXPECT_DRYRUN_EXIT"
  expect_output dry-run "$EXPECT_DRYRUN_OUTPUT"
  compare_snapshots dry-run before-dry-run after-dry-run packages pacman tree sums state
fi

if has_stage apply; then
  log "== apply"
  # shellcheck disable=SC2086
  run_apply apply apply -c "$PROFILE" $APPLY_ARGS
  expect_exit apply "$EXPECT_APPLY_EXIT"
  expect_output apply "$EXPECT_APPLY_OUTPUT"
fi

if has_stage assert; then
  run_assertions apply
fi

if has_stage reapply; then
  log "== reapply"
  # mtimes have one-second resolution on some filesystems and the whole
  # scenario can finish inside one; without this a rewrite could hide.
  sleep 1.1
  snapshot before-reapply
  # shellcheck disable=SC2086
  run_apply reapply apply -c "$PROFILE" $APPLY_ARGS
  snapshot after-reapply
  expect_exit reapply "$EXPECT_REAPPLY_EXIT"
  expect_output reapply "$EXPECT_REAPPLY_OUTPUT"
  # A converged host leaves a second apply nothing to do. The snapshots below
  # cannot see a command that ran and happened to change nothing, and the
  # summary can: it has to say `0 changed`.
  executed="$(summary_count reapply changed)"
  if [[ "$executed" == "$EXPECT_REAPPLY_EXECUTED" ]]; then
    check "reapply:nothing-executed" pass ""
  else
    check "reapply:nothing-executed" fail \
      "$executed items executed, expected $EXPECT_REAPPLY_EXECUTED: $(grep -E '✔ ok|✘ failed' "$OUT/reapply.out" | head -n5 | tr -s ' ' | tr '\n' ';')"
  fi
  compare_snapshots reapply before-reapply after-reapply packages pacman tree sums
fi

if has_stage drift; then
  log "== drift"
  run_fluxion status status -c "$PROFILE" --format json
  expect_exit status 0
  run_fluxion diff diff -c "$PROFILE" --format json
  expect_exit diff 0

  drift=()
  for pair in "missing:$EXPECT_STATUS_MISSING" "unknown:$EXPECT_STATUS_UNKNOWN" \
    "stateOnly:$EXPECT_STATUS_STATE_ONLY" "versionDrift:$EXPECT_STATUS_VERSION_DRIFT"; do
    key="${pair%%:*}"
    expected="${pair##*:}"
    actual="$(jq -r ".summary.$key" "$OUT/status.out" 2>/dev/null || echo "?")"
    [[ "$actual" == "$expected" ]] || drift+=("$key=$actual (expected $expected)")
  done
  if ((${#drift[@]} == 0)); then
    check "drift:status" pass ""
  else
    check "drift:status" fail "${drift[*]}: $(jq -c '[.items[] | select(.status != "installed") | {step, key, status, detail}]' "$OUT/status.out" 2>/dev/null | cut -c1-400)"
  fi

  # `diff` lists exactly what `status` does not call installed, so the two
  # views of one report have to agree.
  expected_changes=$((EXPECT_STATUS_MISSING + EXPECT_STATUS_UNKNOWN + EXPECT_STATUS_STATE_ONLY + EXPECT_STATUS_VERSION_DRIFT))
  changes="$(jq -r '.changes | length' "$OUT/diff.out" 2>/dev/null || echo "?")"
  if [[ "$changes" == "$expected_changes" ]]; then
    check "drift:diff" pass ""
  else
    check "drift:diff" fail "diff reports $changes changes, expected $expected_changes"
  fi

  run_assertions final
fi

if has_stage transcript; then
  log "== transcript"
  if [[ -f "$SCENARIO_DIR/transcript" ]]; then
    run_transcript "$SCENARIO_DIR/transcript"
  else
    check "transcript:syntax" fail "the scenario has no transcript file"
  fi
fi

cp -R "$STATE_DIR" "$OUT/state" 2>/dev/null || true

# --- verdict -----------------------------------------------------------------
#
#   PASS   every check passed
#   FAIL   a check failed that no KNOWN_BUGS entry covers
#   XFAIL  the only failures are the ones KNOWN_BUGS says to expect
#   XPASS  a check KNOWN_BUGS expects to fail passed — the bug is fixed, or
#          the scenario stopped exercising it; either way the entry must go.
#          Counted as a failure so it cannot be left behind.

declare -A known=()
for entry in "${KNOWN_BUGS[@]}"; do
  known["${entry%%|*}"]="${entry#*|}"
done

unexpected=() expected=() fixed=()
declare -A seen=()
while IFS=$'\t' read -r status id message; do
  seen["$id"]=1
  if [[ "$status" == fail ]]; then
    if [[ -n "${known[$id]:-}" ]]; then
      expected+=("$id: ${known[$id]}")
    else
      unexpected+=("$id: $message")
    fi
  elif [[ -n "${known[$id]:-}" ]]; then
    fixed+=("$id: passes now; remove it from KNOWN_BUGS (${known[$id]})")
  fi
done <"$OUT/checks.tsv"

for id in "${!known[@]}"; do
  [[ -n "${seen[$id]:-}" ]] || unexpected+=("$id: listed in KNOWN_BUGS but no such check ran")
done

{
  if ((${#unexpected[@]})); then
    echo FAIL
  elif ((${#fixed[@]})); then
    echo XPASS
  elif ((${#expected[@]})); then
    echo XFAIL
  else
    echo PASS
  fi
  ((${#unexpected[@]})) && printf 'fail   %s\n' "${unexpected[@]}"
  ((${#fixed[@]})) && printf 'xpass  %s\n' "${fixed[@]}"
  ((${#expected[@]})) && printf 'xfail  %s\n' "${expected[@]}"
} >"$OUT/result"

log ""
log "== result"
cat "$OUT/result"
