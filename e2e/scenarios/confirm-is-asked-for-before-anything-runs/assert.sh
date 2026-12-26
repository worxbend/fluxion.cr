# One of the two `confirm` items has nothing to do: what it creates is there.
touch "$HOME/e2e-confirm-made"

# --- without --yes: refused, and nothing was started -------------------------

fluxion_run unapproved apply --no-tui -c "$E2E_PROFILE"
# 2: the fix is on the command line.
exit_is unapproved 2
output_contains unapproved 'wipe/wipe-scratch'
output_contains unapproved '--yes'
output_contains unapproved 'Nothing was changed'
# Only what still has work to do is named.
output_lacks unapproved 'already-made'
path_absent "$HOME/e2e-confirm-groundwork.log"
path_absent "$HOME/e2e-confirm-wiped.log"
path_absent "$E2E_STATE_DIR"

# A phase that holds no such item runs without it.
fluxion_run one-phase apply --no-tui -c "$E2E_PROFILE" --phase prepare
exit_is one-phase 0
file_content "$HOME/e2e-confirm-groundwork.log" $'laid\n'

# A preview needs no approval, and says which items an apply will want it for.
fluxion_run preview dry-run -c "$E2E_PROFILE"
exit_is preview 0
output_contains preview 'wipe-scratch .*would run'
# shellcheck disable=SC2016  # the backticks are text to match, not a command
output_contains preview 'declares `confirm`: an apply runs this only with --yes'

# --- with --yes ---------------------------------------------------------------

fluxion_run approved apply --no-tui --yes -c "$E2E_PROFILE"
exit_is approved 0
file_content "$HOME/e2e-confirm-wiped.log" $'wiped\n'
file_content "$HOME/e2e-confirm-groundwork.log" $'laid\n'

# --- and once it is done, there is nothing left to approve --------------------

fluxion_run converged apply --no-tui -c "$E2E_PROFILE"
exit_is converged 0
executed_is converged 0
file_content "$HOME/e2e-confirm-wiped.log" $'wiped\n'
