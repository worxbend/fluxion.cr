#!/usr/bin/env bash
# Runs e2e scenarios, each in a fresh container. Invoked as `./dev e2e`.
#
# This is the host side: it builds the image, starts one container per
# scenario, hands over to e2e/lib/scenario.sh inside it, and collects the
# logs. `fluxion apply` only ever runs inside those containers.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
# shellcheck source=e2e/lib/host.sh
source "$ROOT/e2e/lib/host.sh"

SCENARIOS_DIR="$ROOT/e2e/scenarios"
TESTER_UID=1000

jobs="${FLUXION_E2E_JOBS:-4}"
os="${FLUXION_E2E_OS:-cachyos}"
build=true
keep=false
list=false
shell=false
shell_systemd=false
names=()

while (($#)); do
  case "$1" in
    -j | --jobs) jobs=$2; shift 2 ;;
    -j*) jobs=${1#-j}; shift ;;
    --jobs=*) jobs=${1#*=}; shift ;;
    --os) os=$2; shift 2 ;;
    --os=*) os=${1#*=}; shift ;;
    --no-build) build=false; shift ;;
    --keep) keep=true; shift ;;
    --list) list=true; shift ;;
    --shell) shell=true; shift ;;
    --systemd) shell_systemd=true; shift ;;
    -h | --help) exec "$ROOT/dev" help ;;
    -*) die "e2e: unknown option $1" ;;
    *) names+=("${1%/}"); shift ;;
  esac
done
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || die "--jobs wants a positive number, got '$jobs'"

all_scenarios() {
  local dir
  for dir in "$SCENARIOS_DIR"/*/; do
    [[ -d "$dir" ]] && basename "$dir"
  done
}

if $list; then
  all_scenarios
  exit 0
fi

everything=false
if ((${#names[@]} == 0)) && ! $shell; then
  mapfile -t names < <(all_scenarios)
  everything=true
fi
for name in "${names[@]}"; do
  name="${name##*/}"
  [[ -d "$SCENARIOS_DIR/$name" ]] || die "no scenario '$name' under e2e/scenarios (try ./dev e2e --list)"
done
names=("${names[@]##*/}")

# One value out of a scenario.conf, read in a subshell so a scenario cannot
# leak settings into the next one. The file is assignments only.
# shellcheck disable=SC2034  # REPO and default are read by the sourced file and the eval
conf_value() {
  local name=$1 key=$2 default=$3
  (
    REPO=/repo
    HOME=/home/tester
    eval "$key=\$default"
    # shellcheck disable=SC1090
    [[ -f "$SCENARIOS_DIR/$name/scenario.conf" ]] && source "$SCENARIOS_DIR/$name/scenario.conf"
    printf '%s' "${!key}"
  )
}

# A scenario that sets HEAVY=1 downloads gigabytes. It runs when it is named,
# or when FLUXION_E2E_HEAVY=1; a plain `./dev e2e` leaves it out and says so.
if $everything && [[ "${FLUXION_E2E_HEAVY:-0}" != 1 ]]; then
  light=() heavy=()
  for name in "${names[@]}"; do
    if [[ "$(conf_value "$name" HEAVY 0)" == 1 ]]; then
      heavy+=("$name")
    else
      light+=("$name")
    fi
  done
  names=("${light[@]}")
  ((${#heavy[@]})) && echo "e2e: leaving out ${heavy[*]} (HEAVY=1; name it, or set FLUXION_E2E_HEAVY=1)" >&2
fi

# --- containers --------------------------------------------------------------

# systemd as PID 1 without --privileged: its own cgroup namespace, a writable
# cgroup tree (Docker 28+), and CAP_SYS_ADMIN for the mounts it makes at boot.
# Where AppArmor is on (Ubuntu, so GitHub's runners) Docker's default profile
# denies those mounts whatever the capabilities say, hence the opt-out; it is
# a no-op on a host without AppArmor.
#
# /tmp is mounted `exec` because it is on a real machine (systemd's tmp.mount
# is nosuid,nodev and no more), while Docker's default for a tmpfs is noexec:
# rustup-init, juliaup and cargo-binstall all unpack a binary under /tmp and
# run it, and failed here for a reason no workstation has.
SYSTEMD_OPTS=(
  --cgroupns=private
  --security-opt writable-cgroups=true
  --security-opt apparmor=unconfined
  --cap-add SYS_ADMIN
  --tmpfs /run --tmpfs /run/lock --tmpfs /tmp:exec
  -e container=docker
)
if [[ -n "${FLUXION_E2E_SYSTEMD_OPTS:-}" ]]; then
  read -r -a SYSTEMD_OPTS <<<"$FLUXION_E2E_SYSTEMD_OPTS"
fi

# start_container MODE NAME — prints the container id.
start_container() {
  local mode=$1 name=$2
  local opts=(
    --detach
    --label fluxion-e2e=1
    --label "fluxion-e2e.worktree=$WORKTREE_ID"
    --label "fluxion-e2e.run=$RUN_ID"
    --label "fluxion-e2e.scenario=$name"
    --hostname e2e
    -v "$ROOT:/repo:ro"
    -v "$PKG_VOLUME:/var/cache/fluxion-e2e/pkg"
  )
  if [[ "$mode" == systemd ]]; then
    docker run "${opts[@]}" "${SYSTEMD_OPTS[@]}" "$IMAGE" /sbin/init
  else
    docker run "${opts[@]}" --init "$IMAGE" sleep infinity
  fi
}

# Blocks until systemd has finished booting, and gives the test user a
# session manager of its own so `systemctl --user` works.
wait_for_systemd() {
  local cid=$1 state="" _
  for _ in $(seq 1 120); do
    state="$(docker exec "$cid" systemctl is-system-running 2>/dev/null || true)"
    case "$state" in running | degraded) break ;; esac
    sleep 0.5
  done
  case "$state" in
    running) ;;
    degraded)
      echo "systemd booted degraded:"
      docker exec "$cid" systemctl --failed --no-legend --plain || true
      ;;
    *)
      echo "systemd did not finish booting (state: ${state:-none})"
      return 1
      ;;
  esac
  docker exec "$cid" loginctl enable-linger tester
  for _ in $(seq 1 60); do
    docker exec "$cid" test -S "/run/user/$TESTER_UID/bus" && return 0
    sleep 0.25
  done
  echo "the user manager for tester did not start"
  return 1
}

exec_env() {
  local mode=$1
  if [[ "$mode" == systemd ]]; then
    printf '%s\n' -e "XDG_RUNTIME_DIR=/run/user/$TESTER_UID" \
      -e "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$TESTER_UID/bus"
  fi
}

# --- one scenario ------------------------------------------------------------

run_scenario() {
  local name=$1
  local out="$ARTIFACTS/$name"
  mkdir -p "$out"

  local mode sudo_mode timeout started=$SECONDS cid="" verdict=FAIL
  mode="$(conf_value "$name" MODE plain)"
  sudo_mode="$(conf_value "$name" SUDO nopasswd)"
  timeout="$(conf_value "$name" TIMEOUT 900)"

  {
    echo "scenario $name (mode $mode, sudo $sudo_mode, os $os, image $IMAGE)"
    if ! cid="$(start_container "$mode" "$name")"; then
      echo "could not start the container"
    elif [[ "$mode" == systemd ]] && ! wait_for_systemd "$cid"; then
      echo "fail   harness: systemd mode did not come up" >"$out/result.harness"
    elif ! docker exec --user root "$cid" /e2e/lib/sudo-mode.sh "$sudo_mode"; then
      echo "fail   harness: could not set up SUDO=$sudo_mode" >"$out/result.harness"
    else
      local env=()
      mapfile -t env < <(exec_env "$mode")
      local code=0
      timeout --signal=TERM --kill-after=30 "$timeout" \
        docker exec --user tester --workdir /home/tester "${env[@]}" \
        "$cid" /e2e/lib/scenario.sh "$name" || code=$?
      case "$code" in
        0) ;;
        124 | 137) echo "fail   harness: scenario exceeded its ${timeout}s TIMEOUT" >"$out/result.harness" ;;
        *) echo "fail   harness: scenario.sh exited $code" >"$out/result.harness" ;;
      esac
    fi

    if [[ -n "$cid" ]]; then
      docker exec --user root "$cid" /e2e/lib/harvest-cache.sh || true
      docker cp "$cid:/e2e-out/." "$out/" >/dev/null 2>&1 || true
      docker exec --user root "$cid" cat /var/log/pacman.log >"$out/pacman.log" 2>/dev/null || true
      if [[ "$mode" == systemd ]]; then
        docker exec --user root "$cid" journalctl --no-pager -b >"$out/journal.log" 2>&1 || true
      fi
      docker logs "$cid" >"$out/container.log" 2>&1 || true
    fi
  } >"$out/runner.log" 2>&1

  if [[ -f "$out/result.harness" ]]; then
    { echo FAIL; cat "$out/result.harness"; [[ -f "$out/result" ]] && tail -n +2 "$out/result"; } >"$out/result.tmp"
    mv "$out/result.tmp" "$out/result"
    rm -f "$out/result.harness"
  elif [[ ! -f "$out/result" ]]; then
    printf 'FAIL\nfail   harness: the scenario produced no result (see runner.log)\n' >"$out/result"
  fi
  verdict="$(head -n1 "$out/result")"
  echo "$((SECONDS - started))" >"$out/seconds"

  if [[ -n "$cid" ]]; then
    if $keep && [[ "$verdict" == FAIL || "$verdict" == XPASS ]]; then
      echo "$cid" >"$out/container.kept"
    else
      docker rm --force --volumes "$cid" >/dev/null 2>&1 || true
    fi
  fi

  # One line per finished scenario, as they finish.
  printf '%-6s %-40s %4ss\n' "$verdict" "$name" "$(cat "$out/seconds")"
}

# --- main --------------------------------------------------------------------

if $build; then
  "$ROOT/dev" build >/dev/null
fi

PKG_VOLUME="$PKG_VOLUME_PREFIX-$os"
docker volume inspect "$PKG_VOLUME" >/dev/null 2>&1 ||
  docker volume create --label fluxion-e2e=1 "$PKG_VOLUME" >/dev/null

IMAGE="$(e2e_image "$os")"
RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"

if $shell; then
  mode=plain
  name="${names[0]:-}"
  [[ -n "$name" ]] && mode="$(conf_value "$name" MODE plain)"
  $shell_systemd && mode=systemd
  cid="$(start_container "$mode" "${name:-shell}")"
  trap 'docker rm --force --volumes "$cid" >/dev/null 2>&1 || true' EXIT
  [[ "$mode" == systemd ]] && wait_for_systemd "$cid"
  [[ -n "$name" ]] && docker exec --user root "$cid" /e2e/lib/sudo-mode.sh "$(conf_value "$name" SUDO nopasswd)"
  mapfile -t env < <(exec_env "$mode")
  workdir=/home/tester
  [[ -n "$name" ]] && workdir="/repo/e2e/scenarios/$name"
  echo "container ${cid:0:12} ($mode, $os); the repo is at /repo (read-only); it is removed on exit" >&2
  [[ -n "$name" ]] && echo "run the whole scenario with: /e2e/lib/scenario.sh $name" >&2
  docker exec -it --user tester --workdir "$workdir" "${env[@]}" "$cid" bash || true
  exit 0
fi

ARTIFACTS="$DEV_OUT/e2e/$RUN_ID"
mkdir -p "$ARTIFACTS"
ln -sfn "$RUN_ID" "$DEV_OUT/e2e/latest"

cleanup() {
  local ids
  # Background scenario jobs first, or they would start containers after the
  # sweep below.
  # shellcheck disable=SC2046
  kill $(jobs -p) 2>/dev/null || true
  wait 2>/dev/null || true
  $keep && return 0
  ids="$(docker ps -aq --filter "label=fluxion-e2e.run=$RUN_ID")"
  # shellcheck disable=SC2086
  [[ -n "$ids" ]] && docker rm --force --volumes $ids >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

echo "e2e: ${#names[@]} scenario(s), $jobs at a time, on $os — logs in .dev/e2e/$RUN_ID" >&2

started=$SECONDS
for name in "${names[@]}"; do
  while (($(jobs -pr | wc -l) >= jobs)); do
    wait -n || true
  done
  run_scenario "$name" &
done
wait || true

# --- report ------------------------------------------------------------------

pass=0 fail=0 xfail=0 xpass=0
details=""
for name in "${names[@]}"; do
  result="$ARTIFACTS/$name/result"
  verdict="$(head -n1 "$result" 2>/dev/null || echo FAIL)"
  case "$verdict" in
    PASS) pass=$((pass + 1)) ;;
    XFAIL) xfail=$((xfail + 1)) ;;
    XPASS) xpass=$((xpass + 1)) ;;
    *) fail=$((fail + 1)) ;;
  esac
  if [[ "$verdict" != PASS ]]; then
    details+=$'\n'"$verdict $name  (.dev/e2e/$RUN_ID/$name/runner.log)"$'\n'
    details+="$(tail -n +2 "$result" 2>/dev/null | sed 's/^/    /')"$'\n'
    [[ -f "$ARTIFACTS/$name/container.kept" ]] &&
      details+="    container kept: docker exec -it -u tester $(cut -c1-12 "$ARTIFACTS/$name/container.kept") bash"$'\n'
  fi
done

{
  printf '%s' "$details"
  echo
  echo "e2e: $pass passed, $fail failed, $xfail known-bug (xfail), $xpass fixed-but-still-marked (xpass) in $((SECONDS - started))s"
} | tee "$ARTIFACTS/summary.txt"

((fail == 0 && xpass == 0))
