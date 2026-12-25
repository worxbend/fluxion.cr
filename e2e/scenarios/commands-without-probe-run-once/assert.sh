if [[ "$E2E_STAGE" == apply ]]; then
  file_content "$HOME/one-off.log" $'ran\n'
  state_has append-line e2e-commands-run-once
  return 0
fi

# After the re-apply the command has still run exactly once, and `status`
# calls it applied (the drift stage requires 0 unknown and 0 missing).
file_content "$HOME/one-off.log" $'ran\n'
output_contains reapply 'append-line.*skipped'
output_contains status '"status":"installed"'

# --force is the way to run it again regardless.
fluxion_run force apply -c "$E2E_PROFILE" --force
exit_is force 0
executed_is force 1
file_content "$HOME/one-off.log" $'ran\nran\n'
