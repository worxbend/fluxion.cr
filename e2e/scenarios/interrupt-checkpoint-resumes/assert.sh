if [[ "$E2E_STAGE" == final ]]; then
  file_content "$HOME/a1.log" $'a1\n'
  file_content "$HOME/a2.log" $'a2\n'
  file_content "$HOME/b.log" $'b\n'
  return 0
fi

# Stopped at the checkpoint: what came before it ran, nothing after it did.
file_content "$HOME/a1.log" $'a1\n'
path_absent "$HOME/a2.log"
path_absent "$HOME/b.log"

# The command the first run printed. It must pass the checkpoint — not stop
# at it again — and reach both the rest of that phase and the next one.
resume="$(sed -n 's/^Resume with: fluxion //p' "$E2E_OUT/apply.out" | head -n1)"
# shellcheck disable=SC2086  # the printed command line, word for word
fluxion_run resume $resume
exit_is resume 0
executed_is resume 2
output_lacks resume 'paused'
file_content "$HOME/a1.log" $'a1\n'
file_content "$HOME/a2.log" $'a2\n'
file_content "$HOME/b.log" $'b\n'

# And a third run has nothing left to do, checkpoint included.
fluxion_run third apply -c "$E2E_PROFILE"
exit_is third 0
executed_is third 0

# Forgetting the checkpoint arms it again — and it stops a run on its own
# account, with nothing before it left to do.
fluxion_run forget state forget -c "$E2E_PROFILE" --item relogin
exit_is forget 0
fluxion_run rearmed apply -c "$E2E_PROFILE"
exit_is rearmed 75
executed_is rearmed 0
fluxion_run after-rearmed apply -c "$E2E_PROFILE"
exit_is after-rearmed 0
