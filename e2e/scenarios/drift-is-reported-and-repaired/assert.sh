pkg_installed tree bc
file_content "$HOME/drift-app.conf" $'managed=true\n'

# Only once: the final pass re-checks the post-conditions above.
[[ "$E2E_STAGE" == apply ]] || return 0

# Someone removes a package and a file behind Fluxion's back. State still
# says both were applied; the host is what counts.
sudo pacman -Rns --noconfirm tree >/dev/null
rm "$HOME/drift-app.conf"

fluxion_run drift-status status -c "$E2E_PROFILE" --format json
exit_is drift-status 0
equals "status counts both as missing" "$(jq -r '.summary.missing' "$E2E_OUT/drift-status.out")" "2"
equals "status names the removed package" \
  "$(jq -r '[.items[] | select(.status == "missing") | .key] | sort | join(",")' "$E2E_OUT/drift-status.out")" \
  "$HOME/drift-app.conf,tree"

fluxion_run drift-diff diff -c "$E2E_PROFILE" --format json
equals "diff lists the two changes" "$(jq -r '.changes | length' "$E2E_OUT/drift-diff.out")" "2"

# A script asking "is this machine in sync?" gets its answer as an exit code.
fluxion_run drift-diff-exit diff -c "$E2E_PROFILE" --exit-code
exit_is drift-diff-exit 10

# A preview is host-aware too: it lists the two missing items and nothing else.
fluxion_run drift-dry-run dry-run -c "$E2E_PROFILE"
output_contains drift-dry-run '^Summary: 2 would run · 1 unchanged · 0 skipped · 0 failed$'

fluxion_run drift-plan plan -c "$E2E_PROFILE"
output_contains drift-plan 'tree +would run'
output_contains drift-plan 'bc +up to date'
output_contains drift-plan '^Plan: 2 to run · 1 up to date · 0 unknown'

# A plain apply repairs exactly the drift.
fluxion_run drift-apply apply -c "$E2E_PROFILE"
exit_is drift-apply 0
executed_is drift-apply 2
pkg_installed tree
file_content "$HOME/drift-app.conf" $'managed=true\n'

fluxion_run repaired-diff diff -c "$E2E_PROFILE" --exit-code
exit_is repaired-diff 0
