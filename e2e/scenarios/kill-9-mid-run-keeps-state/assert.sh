pkg_absent tree

# A bootstrap dies half-way: power loss, the OOM killer, a closed terminal.
fluxion apply -c "$E2E_PROFILE" >"$E2E_OUT/killed.out" 2>&1 </dev/null &
pid=$!
for _ in $(seq 1 600); do
  [[ -f "$HOME/slow-started" ]] && break
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.2
done
file_exists "$HOME/slow-started"
kill -9 "$pid"
wait "$pid" 2>/dev/null || true
sed 's/^/  | /' "$E2E_OUT/killed.out"
# The orphaned child is not what this scenario is about.
pkill -9 -f 'sleep 600' || true

pkg_installed tree
path_absent "$HOME/slow-finished"

# Everything that finished before the kill is on record.
state_has count-early-run e2e-kill-9
state_has tree e2e-kill-9
state_lacks slow-command e2e-kill-9

# The next apply carries on from there: nothing that finished runs again.
touch "$HOME/be-quick"
transactions="$(grep -c '\[ALPM\] transaction completed' /var/log/pacman.log)"
fluxion_run resumed apply -c "$E2E_PROFILE"
exit_is resumed 0
executed_is resumed 1
output_contains resumed 'count-early-run.*skipped'
output_contains resumed 'tree.*skipped'
file_content "$HOME/early.log" $'early\n'
file_exists "$HOME/slow-finished"
equals "pacman ran no further transaction" \
  "$(grep -c '\[ALPM\] transaction completed' /var/log/pacman.log)" "$transactions"
state_has slow-command e2e-kill-9
