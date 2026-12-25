# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/pacman-local-repo.sh"

# This machine's only repository is the local one, so that the upgrade the
# scenario provokes is confined to it and does not depend on how far the real
# mirrors have moved since the image was built.
sudo sed -i '/^\[options\]/,$ { /^\[options\]/b; /^\[/,$d }' /etc/pacman.conf
printf '\n[fluxion-e2e]\nSigLevel = Optional TrustAll\nServer = file:///srv/fluxion-e2e-repo\n' |
  sudo tee -a /etc/pacman.conf >/dev/null
equals "one repository" "$(pacman-conf --repo-list)" "fluxion-e2e"

local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-hello 1
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-world 1
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-installed 1
local_repo_index /srv/fluxion-e2e-repo fluxion-e2e
sudo pacman -Sy --noconfirm fluxion-e2e-installed >/dev/null
# That sync was a while ago. pacman only fetches a database newer than its
# copy, and without this both are written within the same second.
sudo touch -d '3 days ago' /var/lib/pacman/sync/fluxion-e2e.db

# The mirror moves on: version 1 of everything is replaced by version 2. The
# sync database on this machine still names the files that are gone — the
# state a workstation is in a few days after its last `pacman -Syu`.
rm /srv/fluxion-e2e-repo/*.pkg.tar.zst
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-hello 2
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-world 2
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-installed 2
local_repo_index /srv/fluxion-e2e-repo fluxion-e2e

cmd_fails "a plain install asks the mirror for a file it no longer has" \
  sudo pacman -S --noconfirm --needed fluxion-e2e-hello
pkg_absent fluxion-e2e-hello fluxion-e2e-world
