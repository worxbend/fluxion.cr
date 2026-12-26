# on_terminal NAME ARGS... — fluxion on a terminal of its own, the password
# typed whenever sudo asks there. A new terminal each time, so sudo has no
# credential cached for it.
on_terminal() {
  local name=$1 code=0
  shift
  /e2e/lib/pty-run --timeout 120 \
    --on '\[sudo\] password for [^:]*: ' "$E2E_SUDO_PASSWORD\n" \
    -- fluxion "$@" >"$E2E_OUT/$name.out" 2>&1 </dev/null || code=$?
  echo "$code" >"$E2E_OUT/$name.exit"
  sed 's/^/  | /' "$E2E_OUT/$name.out"
}

prompts() { grep -a -c '\[sudo\] password for' "$E2E_OUT/$1.out" || true; }

# --- a file handed to another owner, in a directory of one's own -------------

equals "owner: asked once" "$(prompts apply)" "1"
output_lacks apply 'a password is required'
file_owner /home/tester/e2e-owned-by-root.conf root:root
file_exists "$HOME/e2e-ran-first"

# --- sudo written the ways people write it ----------------------------------

on_terminal scripts apply --no-tui -c "$E2E_SCENARIO_DIR/scripts.yaml"
exit_is scripts 0
equals "scripts: asked once, up front" "$(prompts scripts)" "1"
output_contains scripts '1 step needs root \(sudo-spellings\)'
file_owner /opt/e2e-sudo-quoted root:root
file_owner /opt/e2e-sudo-path root:root
file_owner /opt/e2e-sudo-variable root:root

# ...and the word in a comment is not a call.
on_terminal comment apply --no-tui -c "$E2E_SCENARIO_DIR/comment.yaml"
exit_is comment 0
equals "comment: not asked" "$(prompts comment)" "0"
file_exists "$HOME/e2e-comment-ran"

# --- files only root can read ------------------------------------------------

secret="$E2E_SCENARIO_DIR/secret.yaml"
on_terminal secret-first apply --no-tui -c "$secret"
exit_is secret-first 0
equals "secret: asked once to write them" "$(prompts secret-first)" "1"
file_mode /etc/e2e-secret.conf 600
cmd_ok "the hidden file is there" as_root test -f /etc/e2e-private/hidden.conf

# Converged. Nothing is left to do as root, so nothing is asked: not on a
# terminal, and not where there is no terminal to ask on.
on_terminal secret-again apply --no-tui -c "$secret"
exit_is secret-again 0
equals "secret: a converged machine is not asked" "$(prompts secret-again)" "0"
executed_is secret-again 0
fluxion_run secret-unattended apply -c "$secret"
exit_is secret-unattended 0
executed_is secret-unattended 0

# The read-only commands answer without going near sudo, and the same way
# whether or not a credential happens to be cached.
fluxion_run secret-status status -c "$secret" --exit-code
exit_is secret-status 0
output_lacks secret-status 'unknown'
fluxion_run secret-diff diff -c "$secret" --exit-code
exit_is secret-diff 0
fluxion_run secret-dry-run dry-run -c "$secret"
output_contains secret-dry-run '^Summary: 0 would run · 2 unchanged'

# What can be seen without root still is: a changed mode is drift, and
# repairing it is root work, asked for once.
as_root chmod 0644 /etc/e2e-secret.conf
fluxion_run secret-drifted status -c "$secret" --exit-code
exit_is secret-drifted 10
output_contains secret-drifted 'secret .*mode is 0644, want 0600'
on_terminal secret-repair apply --no-tui -c "$secret"
exit_is secret-repair 0
equals "secret: asked once to repair the mode" "$(prompts secret-repair)" "1"
file_mode /etc/e2e-secret.conf 600

# Content of the same size cannot be seen without root. `--re-probe` is the
# way to have it checked anyway: it asks, compares as root and repairs.
printf 'token=other\n' | as_root tee /etc/e2e-secret.conf >/dev/null
on_terminal secret-reprobe apply --no-tui --re-probe -c "$secret"
exit_is secret-reprobe 0
equals "secret: --re-probe asks, to look" "$(prompts secret-reprobe)" "1"
equals "secret: --re-probe repaired the content" "$(as_root cat /etc/e2e-secret.conf)" "token=first"
