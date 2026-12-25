# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/pacman-local-repo.sh"

# Installed straight from the files: no repository is needed to remove them.
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-provider 1 "provides = fluxion-e2e-virtual"
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-member-a 1 "group = fluxion-e2e-group"
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-member-b 1 "group = fluxion-e2e-group"
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-plain 1
sudo pacman -U --noconfirm /srv/fluxion-e2e-repo/fluxion-e2e-provider-*.pkg.tar.zst \
  /srv/fluxion-e2e-repo/fluxion-e2e-member-a-*.pkg.tar.zst /srv/fluxion-e2e-repo/fluxion-e2e-plain-*.pkg.tar.zst >/dev/null

# The trap: pacman -Q answers for a name that is only provided, and pacman -R
# does not know it.
equals "pacman -Q answers for the provided name with the provider" \
  "$(pacman -Qq fluxion-e2e-virtual)" "fluxion-e2e-provider"
cmd_fails "pacman -R knows no such target" sudo pacman -Rns --noconfirm fluxion-e2e-virtual
# One member of the group is installed, not all of them.
equals "one member of the group is installed" "$(pacman -Qgq fluxion-e2e-group)" "fluxion-e2e-member-a"
