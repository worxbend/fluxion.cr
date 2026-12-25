# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/pacman-local-repo.sh"

local_repo_key
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-hello 1
local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-world 1
local_repo_index /srv/fluxion-e2e-repo fluxion-e2e

# The key is made here, so its fingerprint is only known now.
install -d /var/tmp/fluxion-e2e-profile
sed "s/@FINGERPRINT@/$LOCAL_REPO_FINGERPRINT/" profile.template.yaml \
  >/var/tmp/fluxion-e2e-profile/profile.yaml

cmd_fails "pacman does not know the key yet" pacman-key --list-keys "$LOCAL_REPO_FINGERPRINT"
cmd_fails "the repository is not configured yet" pacman-conf --repo fluxion-e2e
sudo cp -p /etc/pacman.conf /var/tmp/pacman.conf.pristine
