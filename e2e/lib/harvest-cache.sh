#!/usr/bin/env bash
# Copies the packages this container downloaded into the shared cache volume.
# Runs inside the container, as root, after a scenario.
#
# Safe with any number of containers doing it at once: each file is copied to
# a name unique to this container and then renamed into place. A rename is
# atomic, and two containers that downloaded the same package hold the same
# bytes, so whichever rename lands last changes nothing. pacman never writes
# to the shared directory itself — its first CacheDir is the container's own.
set -euo pipefail

src=/var/cache/pacman/pkg
dst=/var/cache/fluxion-e2e/pkg

[[ -d "$dst" && -w "$dst" ]] || exit 0

shopt -s nullglob
copied=0
# Signatures first: a package that appears in the shared cache before its
# .sig would send the next container off to download the signature alone.
for file in "$src"/*.pkg.tar.*.sig "$src"/*.pkg.tar.*; do
  name="$(basename "$file")"
  [[ "$name" == *.part ]] && continue
  # Packages a scenario built for itself (e2e/support/pacman-local-repo.sh).
  # Every container builds its own under the same file name, with different
  # bytes and a different signing key, so one in the shared cache would be
  # handed to the next container as a corrupt or wrongly signed download.
  [[ "$name" == fluxion-e2e-* ]] && continue
  [[ -e "$dst/$name" ]] && continue
  tmp="$dst/.incoming.$(cat /proc/sys/kernel/random/uuid)"
  cp "$file" "$tmp"
  chmod 0644 "$tmp"
  mv -f "$tmp" "$dst/$name"
  copied=$((copied + 1))
done

# Anything a killed container left half-copied, once it is clearly abandoned.
find "$dst" -maxdepth 1 -name '.incoming.*' -mmin +60 -delete 2>/dev/null || true

echo "harvested $copied file(s) into the shared package cache"
