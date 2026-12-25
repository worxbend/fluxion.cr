# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/pacman-local-repo.sh"

local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-hello 1
local_repo_index /srv/fluxion-e2e-repo fluxion-e2e
local_repo_package /srv/fluxion-e2e-retired fluxion-e2e-retiree 1
local_repo_index /srv/fluxion-e2e-retired fluxion-e2e-retired

# Two sections somebody wrote by hand. The first header carries a trailing
# space, as the ones CachyOS ships do; pacman reads it all the same.
sudo tee -a /etc/pacman.conf >/dev/null <<'CONF'

# the server moved
[fluxion-e2e] 
SigLevel = Optional TrustAll
Server = file:///srv/fluxion-e2e-gone

# this one is being retired
[fluxion-e2e-retired]
SigLevel = Optional TrustAll
Server = file:///srv/fluxion-e2e-retired

# a closing remark that belongs to no repository
CONF
equals "both are live before the run" \
  "$(pacman-conf --repo-list | grep -c '^fluxion-e2e')" "2"
pacman-conf --repo-list | grep -v '^fluxion-e2e' >/var/tmp/repositories.before
