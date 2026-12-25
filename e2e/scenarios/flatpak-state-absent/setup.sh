sudo pacman -S --needed --noconfirm flatpak >/dev/null

# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/flatpak-local-repo.sh"
flatpak_local_repo
flatpak remote-add --user --no-gpg-verify e2e-local "file://$FLATPAK_LOCAL_REPO"
sudo flatpak remote-add --system --no-gpg-verify e2e-local "file://$FLATPAK_LOCAL_REPO"

# The application in both installations — the case an unscoped
# `flatpak uninstall` cannot decide — and a runtime branch system-wide only.
flatpak install --user --noninteractive -y e2e-local org.fluxion.e2e.Hello >/dev/null 2>&1
sudo flatpak install --system --noninteractive -y e2e-local org.fluxion.e2e.Hello org.fluxion.e2e.Platform//2 >/dev/null 2>&1

equals "the user has the application" \
  "$(flatpak list --user --app --columns=application)" "org.fluxion.e2e.Hello"
equals "and so does the system" \
  "$(flatpak list --system --app --columns=application)" "org.fluxion.e2e.Hello"
equals "the system has both runtime branches" \
  "$(flatpak list --system --runtime --columns=branch | sort | tr '\n' ' ')" "1 2 "
