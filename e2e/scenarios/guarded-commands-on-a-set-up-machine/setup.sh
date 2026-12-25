touch "$HOME/set-up-by-hand"
as_root touch /opt/e2e-set-up-by-hand
path_absent "$HOME/made-by-fluxion"

# Before anything is applied: the guards answer for the host as it is, so
# only the one command with work to do is listed as to run or missing.
fluxion_run fresh-status status -c "$E2E_PROFILE" --format json
equals "status before the first apply: one item missing" \
  "$(jq -c '.summary | [.missing, .unknown, .installed]' "$E2E_OUT/fresh-status.out")" "[1,0,3]"
fluxion_run fresh-dry-run dry-run -c "$E2E_PROFILE"
output_contains fresh-dry-run '^Summary: 1 would run · 3 unchanged'
output_contains fresh-dry-run 'already-created .*set-up-by-hand already exists'
