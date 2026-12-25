# shellcheck source=/dev/null
. "$E2E_SCENARIO_DIR/../../support/pacman-local-repo.sh"

local_repo_package /srv/fluxion-e2e-repo fluxion-e2e-hello 1
local_repo_index /srv/fluxion-e2e-repo fluxion-e2e
cmd_fails "the repository is not configured yet" pacman-conf --repo fluxion-e2e
