# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/pacman-local-repo.sh"

# A package that came onto the machine as somebody's dependency: pacman
# records why, and removes it as an orphan once nothing needs it.
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-lib 1
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-app 1 "depend = fluxion-e2e-lib"
sudo pacman -U --noconfirm --asdeps /srv/fluxion-e2e-repo/fluxion-e2e-lib-*.pkg.tar.zst >/dev/null
sudo pacman -U --noconfirm /srv/fluxion-e2e-repo/fluxion-e2e-app-*.pkg.tar.zst >/dev/null
cmd_ok "the library is installed as a dependency" pacman -Qqd fluxion-e2e-lib
