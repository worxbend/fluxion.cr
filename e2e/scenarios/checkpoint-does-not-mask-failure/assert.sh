# A phase name that matches nothing is bad input, not a failed dependency.
fluxion_run unknown-phase apply -c "$E2E_PROFILE" --phase no-such-phase
exit_is unknown-phase 2
output_contains unknown-phase 'Unknown phase: no-such-phase'
