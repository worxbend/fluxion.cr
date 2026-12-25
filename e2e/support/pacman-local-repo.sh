# A tiny pacman repository built inside the scenario's container, so a
# scenario can add a third-party repository, sign it or not, move it and take
# it away again without depending on anybody's mirror or keyserver.
# shellcheck shell=bash
#
# Sourced by a scenario's setup.sh:
#
#   . "$E2E_SCENARIO_DIR/../../support/pacman-local-repo.sh"
#   local_repo_key                          # optional: sign what follows
#   local_repo_package DIR NAME VERSION [PKGBUILD-LINE...]
#   local_repo_index DIR REPOSITORY
#
# DIR is created owned by the test user and served as file://DIR. With a key,
# every package and the database get a detached signature, and the public key
# is exported to $LOCAL_REPO_KEY_FILE with its fingerprint in
# $LOCAL_REPO_FINGERPRINT (also written to $LOCAL_REPO_KEY_FILE.fingerprint).

LOCAL_REPO_GNUPGHOME=/var/tmp/fluxion-e2e-gnupg
LOCAL_REPO_KEY_FILE=/var/tmp/fluxion-e2e-repo.asc
LOCAL_REPO_FINGERPRINT=""

# Generates the signing key. Without it the repository is unsigned.
local_repo_key() {
  install -d -m 700 "$LOCAL_REPO_GNUPGHOME"
  GNUPGHOME=$LOCAL_REPO_GNUPGHOME gpg --batch --quiet --passphrase '' \
    --quick-gen-key 'Fluxion E2E <e2e@fluxion.invalid>' ed25519 sign never 2>/dev/null
  LOCAL_REPO_FINGERPRINT="$(GNUPGHOME=$LOCAL_REPO_GNUPGHOME gpg --list-keys --with-colons |
    awk -F: '/^fpr/ { print $10; exit }')"
  GNUPGHOME=$LOCAL_REPO_GNUPGHOME gpg --export --armor >"$LOCAL_REPO_KEY_FILE"
  echo "$LOCAL_REPO_FINGERPRINT" >"$LOCAL_REPO_KEY_FILE.fingerprint"
}

# Builds NAME-VERSION, a package holding one script at /usr/bin/NAME that
# prints "NAME VERSION", into DIR. Extra arguments are PKGBUILD lines, e.g.
# "conflicts=(other)" or "groups=(some-group)".
local_repo_package() {
  local dir=$1 name=$2 version=$3
  shift 3
  # The prefix is what keeps these out of the package cache the containers
  # share (e2e/lib/harvest-cache.sh).
  [[ "$name" == fluxion-e2e-* ]] || { echo "local_repo_package: $name must start with fluxion-e2e-" >&2; return 1; }
  local build
  build="$(mktemp -d)"
  sudo install -d -o "$(id -un)" -g "$(id -gn)" "$dir"
  {
    echo "pkgname=$name"
    echo "pkgver=$version"
    echo "pkgrel=1"
    echo "arch=(any)"
    printf '%s\n' "$@"
    echo "package() {"
    echo "  install -d \"\$pkgdir/usr/bin\""
    echo "  printf '#!/bin/sh\\necho %s %s\\n' \"\$pkgname\" \"\$pkgver\" >\"\$pkgdir/usr/bin/\$pkgname\""
    echo "  chmod 755 \"\$pkgdir/usr/bin/\$pkgname\""
    echo "}"
  } >"$build/PKGBUILD"
  (cd "$build" && PKGDEST="$dir" PKGEXT=.pkg.tar.zst makepkg --force --nodeps >"$build/makepkg.log" 2>&1) ||
    { cat "$build/makepkg.log"; return 1; }
  if [[ -n "$LOCAL_REPO_FINGERPRINT" ]]; then
    GNUPGHOME=$LOCAL_REPO_GNUPGHOME gpg --batch --yes --detach-sign --no-armor \
      "$dir/$name-$version-1-any.pkg.tar.zst"
  fi
  rm -rf "$build"
}

# (Re)writes the database for every package now in DIR.
local_repo_index() {
  local dir=$1 repository=$2
  local sign=()
  [[ -n "$LOCAL_REPO_FINGERPRINT" ]] && sign=(--sign --key "$LOCAL_REPO_FINGERPRINT")
  rm -f "$dir/$repository".db* "$dir/$repository".files*
  (cd "$dir" && GNUPGHOME=$LOCAL_REPO_GNUPGHOME repo-add --quiet "${sign[@]}" \
    "$repository.db.tar.gz" ./*.pkg.tar.zst >/dev/null)
}
