file_content "$HOME/session.log" $'session\n'
[[ "$E2E_STAGE" == apply ]] || { file_content "$HOME/afterwards.log" $'afterwards\n'; return 0; }

path_absent "$HOME/afterwards.log"

# After the logout the same command finishes the job: the phase that asked
# has nothing left to do, so it does not ask again.
fluxion_run second apply -c "$E2E_PROFILE"
exit_is second 0
executed_is second 1
output_lacks second 'Restart required'
file_content "$HOME/session.log" $'session\n'
file_content "$HOME/afterwards.log" $'afterwards\n'

fluxion_run third apply -c "$E2E_PROFILE"
exit_is third 0
executed_is third 0
