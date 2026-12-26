file_content "$HOME/first.log" $'first\n'
file_content "$HOME/second.log" $'second a\n'
file_content "$HOME/local.log" $'local-v1\n'
file_content "$HOME/inline.log" $'inline\n'

edited="$HOME/edited.yaml"
cp "$E2E_PROFILE" "$edited"

# A sibling's command is edited. Only that one runs again: the record of
# `first` is about `first`, not about the step it shares.
# shellcheck disable=SC2016  # $E2E_MODE is text in the profile, for sed to match
sed -i 's/echo "second \$E2E_MODE"/echo "second-v2 $E2E_MODE"/' "$edited"
fluxion_run sibling-edited apply -c "$edited"
exit_is sibling-edited 0
executed_is sibling-edited 1
file_content "$HOME/first.log" $'first\n'
file_content "$HOME/second.log" $'second a\nsecond-v2 a\n'

# A command is added to the step. Only the new one runs.
# shellcheck disable=SC2016  # $HOME is text for the profile, not for this script
sed -i 's|^              - name: second$|              - name: third\n                run: "echo third >> $HOME/third.log"\n              - name: second|' "$edited"
fluxion_run sibling-added apply -c "$edited"
exit_is sibling-added 0
executed_is sibling-added 1
file_content "$HOME/first.log" $'first\n'
file_content "$HOME/second.log" $'second a\nsecond-v2 a\n'
file_content "$HOME/third.log" $'third\n'

# The local script file is edited. It is the work, as much as an inline
# body is, so it runs again — and the inline script beside it does not.
sed -i 's/local-v1/local-v2/' "$HOME/e2e-local.sh"
fluxion_run script-edited apply -c "$edited"
exit_is script-edited 0
executed_is script-edited 1
file_content "$HOME/local.log" $'local-v1\nlocal-v2\n'
file_content "$HOME/inline.log" $'inline\n'

# What a command is run with is part of what it does.
sed -i 's/E2E_MODE: a/E2E_MODE: b/' "$edited"
fluxion_run env-edited apply -c "$edited"
exit_is env-edited 0
executed_is env-edited 1
file_content "$HOME/second.log" $'second a\nsecond-v2 a\nsecond-v2 b\n'
file_content "$HOME/first.log" $'first\n'

# And with nothing edited, nothing runs and nothing is reported as drift.
fluxion_run settled apply -c "$edited"
exit_is settled 0
executed_is settled 0
fluxion_run settled-status status -c "$edited" --exit-code
exit_is settled-status 0
