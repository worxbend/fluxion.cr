file_content "$HOME/quick.log" $'quick\n'
state_has quick-command
rm "$HOME/slow-started"

# One apply under way, in a command that takes a while...
fluxion apply -c "$E2E_PROFILE" --force --phase slow >"$E2E_OUT/first.out" 2>&1 </dev/null &
first=$!
for _ in $(seq 50); do [[ -e "$HOME/slow-started" ]] && break; sleep 0.1; done
file_exists "$HOME/slow-started"

# ...and a second one of the same profile. Each writes the whole state file
# from its own copy, so the second is refused before it does anything.
fluxion_run second apply -c "$E2E_PROFILE" --force --phase quick
exit_is second 5
output_contains second "Another fluxion is applying profile 'e2e-concurrent-applies' \(pid $first\)"
output_contains second 'Nothing was changed'
file_content "$HOME/quick.log" $'quick\n'

# Editing state under the run is refused for the same reason: the run's next
# write would put the record back.
fluxion_run forget state forget -c "$E2E_PROFILE" --item quick-command
exit_is forget 5
output_contains forget 'Another fluxion is applying'

# Looking is not writing: the read-only commands work beside a run.
fluxion_run beside-status status -c "$E2E_PROFILE"
exit_is beside-status 0
fluxion_run beside-dry-run dry-run -c "$E2E_PROFILE"
exit_is beside-dry-run 0

wait "$first" && code=0 || code=$?
equals "the first apply finished undisturbed" "$code" 0
file_content "$HOME/slow.log" $'slow\nsecond\nslow\nsecond\n'
state_has quick-command

# With the first one gone, so is the lock — however it went.
fluxion_run afterwards state forget -c "$E2E_PROFILE" --item quick-command
exit_is afterwards 0
state_lacks quick-command

fluxion apply -c "$E2E_PROFILE" --force --phase slow >"$E2E_OUT/killed.out" 2>&1 </dev/null &
killed=$!
sleep 1
kill -9 "$killed"
wait "$killed" 2>/dev/null || true
pkill -f 'sleep 5' || true
fluxion_run after-kill apply -c "$E2E_PROFILE"
exit_is after-kill 0
output_lacks after-kill 'Another fluxion'
