# Fluxion has returned, so nothing it started may still be running.
for marker in 31415 31416 31417 31418 31419; do
  cmd_fails "no 'sleep $marker' survived the timeout" pgrep -f "sleep $marker"
done
# The step says it was a timeout, and shows what the command had printed.
output_contains apply 'timed out after'
output_contains apply 'e2e-started the build'
