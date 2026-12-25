# A Flatpak repository built inside the scenario's container: one application
# and two branches of the runtime it needs, a few hundred bytes each.
# shellcheck shell=bash
#
# Sourced by a scenario's setup.sh, after flatpak is installed:
#
#   . "$E2E_SCENARIO_DIR/../../support/flatpak-local-repo.sh"
#   flatpak_local_repo            # builds $FLATPAK_LOCAL_REPO
#
# A real application from Flathub drags in a platform runtime of more than a
# gigabyte; these install through exactly the same code in flatpak and take a
# second. The repository holds org.fluxion.e2e.Hello (branch stable), which
# needs org.fluxion.e2e.Platform//1, and org.fluxion.e2e.Platform//2, which
# nothing needs.

FLATPAK_LOCAL_REPO=/var/tmp/fluxion-e2e-flatpak

flatpak_local_repo() {
  local repo=$FLATPAK_LOCAL_REPO work branch
  work="$(mktemp -d)"
  mkdir -p "$work/runtime/files" "$work/runtime/usr" "$work/app/files/bin" "$work/app/export"

  for branch in 1 2; do
    printf '[Runtime]\nname=org.fluxion.e2e.Platform\nruntime=org.fluxion.e2e.Platform/x86_64/%s\nsdk=org.fluxion.e2e.Platform/x86_64/%s\n' \
      "$branch" "$branch" >"$work/runtime/metadata"
    flatpak build-export --runtime "$repo" "$work/runtime" "$branch" >/dev/null
  done

  printf '#!/bin/sh\necho hello\n' >"$work/app/files/bin/hello"
  chmod +x "$work/app/files/bin/hello"
  printf '[Application]\nname=org.fluxion.e2e.Hello\nruntime=org.fluxion.e2e.Platform/x86_64/1\nsdk=org.fluxion.e2e.Platform/x86_64/1\ncommand=hello\n' >"$work/app/metadata"
  flatpak build-export "$repo" "$work/app" stable >/dev/null
  flatpak build-update-repo "$repo" >/dev/null
}
