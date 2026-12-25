# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/pacman-local-repo.sh"

# The local repository is this machine's only one, as in
# pacman-stale-sync-database, so the upgrade is confined to it.
sudo sed -i '/^\[options\]/,$ { /^\[options\]/b; /^\[/,$d }' /etc/pacman.conf
printf '\n[fluxion-e2e]\nSigLevel = Optional TrustAll\nServer = file:///srv/fluxion-e2e-repo\n' |
  sudo tee -a /etc/pacman.conf >/dev/null

for name in hello world installed blocker; do
  local_repo_package /srv/fluxion-e2e-repo "fluxion-e2e-$name" 1
done
local_repo_index /srv/fluxion-e2e-repo fluxion-e2e
sudo pacman -Sy --noconfirm fluxion-e2e-installed fluxion-e2e-blocker >/dev/null
sudo touch -d '3 days ago' /var/lib/pacman/sync/fluxion-e2e.db

# The mirror moves on, and the new version of a package this machine has
# conflicts with another one it has. pacman asks whether to remove that one;
# unattended the answer is no, and the upgrade does not happen.
find /srv/fluxion-e2e-repo -name '*.pkg.tar.zst' -delete
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-hello 2
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-world 2
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-installed 2 "conflict = fluxion-e2e-blocker"
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-blocker 1
local_repo_index /srv/fluxion-e2e-repo fluxion-e2e

pkg_absent fluxion-e2e-hello fluxion-e2e-world
equals "the installed package is at version 1" "$(fluxion-e2e-installed)" "fluxion-e2e-installed 1"
