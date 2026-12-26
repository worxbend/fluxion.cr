path_absent "$HOME/already-created.log"
path_absent "$HOME/already-true.log"
path_absent /opt/e2e-guarded-root
file_content "$HOME/creates-its-own.log" $'ran\n'
file_exists "$HOME/made-by-fluxion"
executed_is apply 1

[[ "$E2E_STAGE" == final ]] || return 0

# The body behind a guarded name is edited. Its guard still holds, so it
# does not run — and it does not stay "about to run" in every preview after.
edited="$HOME/edited.yaml"
# shellcheck disable=SC2016  # $HOME is text in the profile, for sed to match
sed 's/echo ran >> \$HOME\/already-created.log/echo ran-again >> $HOME\/already-created.log/' "$E2E_PROFILE" >"$edited"
cmd_fails "the edit changed the profile" cmp -s "$E2E_PROFILE" "$edited"
fluxion_run edited apply -c "$edited"
exit_is edited 0
executed_is edited 0
path_absent "$HOME/already-created.log"
fluxion_run edited-dry-run dry-run -c "$edited"
output_contains edited-dry-run '^Summary: 0 would run · 4 unchanged'

# What a guard says is asked of the host every time. Take away what it
# looks for and the command is due again, whatever state remembers.
rm "$HOME/made-by-fluxion"
fluxion_run drifted status -c "$edited" --exit-code
exit_is drifted 10
output_contains drifted 'creates-its-own.*made-by-fluxion does not exist'
fluxion_run repaired apply -c "$edited"
exit_is repaired 0
executed_is repaired 1
file_content "$HOME/creates-its-own.log" $'ran\nran\n'
