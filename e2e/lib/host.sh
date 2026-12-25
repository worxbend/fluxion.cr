# Shared by ./dev and e2e/run.sh. Sourced on the host; expects ROOT to be set.
# shellcheck shell=bash
# shellcheck disable=SC2034  # the variables here are for the scripts that source this

CRYSTAL_IMAGE="${FLUXION_CRYSTAL_IMAGE:-crystallang/crystal:1.21.0-alpine}"

# Everything that must not collide between worktrees is keyed by this: the
# checkout's real path, hashed. Two worktrees get two volumes and two image
# tags; two runs from the same worktree share them, which is what makes the
# second one fast.
WORKTREE_ID="$(printf '%s' "$ROOT" | sha256sum | cut -c1-10)"

DEV_OUT="$ROOT/.dev"
DEV_VOLUME="fluxion-dev-$WORKTREE_ID"
# The shards git cache and the pacman package cache hold only immutable,
# content-addressed things, so every worktree shares one of each.
SHARDS_VOLUME="fluxion-dev-shards"
PKG_VOLUME_PREFIX="fluxion-e2e-pkgcache"

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

# Creates a labelled volume the invoking user can write to. A named volume
# starts out owned by root, and the toolchain runs as the host user.
ensure_volume() {
  local name=$1
  docker volume inspect "$name" >/dev/null 2>&1 && return 0
  docker volume create --label fluxion-e2e=1 "$name" >/dev/null
  docker run --rm --label fluxion-e2e=1 --user 0:0 -v "$name:/v" \
    "$CRYSTAL_IMAGE" sh -c "chown $(id -u):$(id -g) /v && chmod 0755 /v"
}

# Serialises a critical section between every process on this host that uses
# the same key, whichever worktree it runs from.
with_host_lock() {
  local key=$1
  shift
  local dir
  dir="${TMPDIR:-/tmp}/fluxion-e2e-locks-$(id -u)"
  mkdir -p "$dir"
  (
    flock 9
    "$@"
  ) 9>"$dir/$key.lock"
}

e2e_base_for() {
  case "$1" in
    cachyos) echo "cachyos/cachyos:latest" ;;
    arch | archlinux) echo "archlinux:latest" ;;
    *) die "unknown --os '$1' (cachyos, arch)" ;;
  esac
}

_build_base_image() {
  local tag=$1 base=$2 refresh=$3
  docker image inspect "$tag" >/dev/null 2>&1 && return 0
  docker build --quiet \
    --build-arg "BASE=$base" --build-arg "REFRESH=$refresh" \
    --label fluxion-e2e=1 \
    -t "$tag" "$ROOT/e2e/image" >/dev/null
}

# Builds (or reuses) the target image for this worktree and prints its id.
#
# Two layers of image. The base — the distro, upgraded, with sudo and the test
# user — depends only on e2e/image and a refresh stamp, so every worktree with
# the same Dockerfile shares one, and it is built under a host-wide lock so
# nine agents starting together build it once. On top of it goes a tiny
# per-worktree layer holding this worktree's binary and in-container runner.
# The caller runs containers from the printed *id*, never from the tag, so a
# rebuild in the same worktree cannot change the binary under a scenario that
# is already running.
e2e_image() {
  local os=$1
  local base refresh hash tag
  base="$(e2e_base_for "$os")"
  refresh="${FLUXION_E2E_REFRESH:-$(date +%G-W%V)}"
  hash="$(cat "$ROOT"/e2e/image/* | sha256sum | cut -c1-10)"
  tag="fluxion-e2e-base:$os-$hash-${refresh//[^A-Za-z0-9_.-]/_}"

  with_host_lock "base-$os-$hash" _build_base_image "$tag" "$base" "$refresh" >&2

  [[ -x "$DEV_OUT/bin/fluxion" ]] || die "no binary at $DEV_OUT/bin/fluxion; run ./dev build"

  local context
  context="$(mktemp -d "$DEV_OUT/image.XXXXXX")"
  cp "$DEV_OUT/bin/fluxion" "$context/fluxion"
  cp -R "$ROOT/e2e/lib" "$context/lib"
  cat >"$context/Dockerfile" <<EOF
FROM $tag
COPY --chown=root:root --chmod=0755 fluxion /usr/local/bin/fluxion
COPY --chown=root:root --chmod=0755 lib /e2e/lib
EOF
  local id
  id="$(docker build --quiet \
    --label fluxion-e2e=1 --label "fluxion-e2e.worktree=$WORKTREE_ID" \
    -t "fluxion-e2e:$os-$WORKTREE_ID" "$context")"
  rm -rf "$context"
  echo "$id"
}
