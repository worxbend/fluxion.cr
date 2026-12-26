output_lacks apply 'this checkpoint does not apply here'
path_absent "$HOME/after.txt"

# The failure is fixed and the same command run again. The checkpoint was
# reached by a failed run, so it has not been passed: this run is the one
# that stops there with the checkpoint's own code.
touch "$HOME/fixed"
fluxion_run fixed apply -c "$E2E_PROFILE"
exit_is fixed 75
output_contains fixed 'E2E: log out and back in\.'
output_lacks fixed 'not counted as passed'
path_absent "$HOME/after.txt"

fluxion_run resumed apply -c "$E2E_PROFILE"
exit_is resumed 0
file_exists "$HOME/after.txt"
output_lacks resumed 'paused'
