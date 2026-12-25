lines() { wc -l <"$1" | tr -d ' '; }

if [[ "$E2E_STAGE" == apply ]]; then
  equals "every one-off ran once" \
    "$(lines ~/runs-first.txt) $(lines ~/runs-second.txt) $(lines ~/runs-local.txt) $(lines ~/runs-alpha.txt) $(lines ~/runs-beta.txt)" \
    "1 1 1 1 1"
  exit 0
fi

# Edit the second inline body and the second named command.
sed -i 's/second v1/second v2/; s/beta v1/beta v2/' "$E2E_PROFILE"
fluxion_run edited-bodies apply -c "$E2E_PROFILE"
exit_is edited-bodies 0
executed_is edited-bodies 2
file_content ~/runs-second.txt $'second v1\nsecond v2\n'
file_content ~/runs-beta.txt $'beta v1\nbeta v2\n'
# Their siblings were recorded as done and nothing about them changed.
file_content ~/runs-first.txt $'first v1\n'
file_content ~/runs-alpha.txt $'alpha v1\n'
file_content ~/runs-local.txt $'local v1 a\n'

# Edit the local script file: the profile does not change at all.
sed -i 's/local v1/local v2/' "$HOME/work-profile/local.sh"
fluxion_run edited-file apply -c "$E2E_PROFILE"
executed_is edited-file 1
file_content ~/runs-local.txt $'local v1 a\nlocal v2 a\n'

# And its arguments.
sed -i 's/args: \["a"\]/args: ["b"]/' "$E2E_PROFILE"
fluxion_run edited-args apply -c "$E2E_PROFILE"
executed_is edited-args 1
file_content ~/runs-local.txt $'local v1 a\nlocal v2 a\nlocal v2 b\n'

# Nothing left to do.
fluxion_run settled apply -c "$E2E_PROFILE"
executed_is settled 0
file_content ~/runs-first.txt $'first v1\n'
