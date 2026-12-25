# The batch failed, so each package got its own transaction: the two real
# ones are installed and recorded, the bad one is neither.
pkg_installed tree bc
pkg_absent fluxion-e2e-no-such-package
state_has tree
state_has bc
state_lacks fluxion-e2e-no-such-package

# A tolerated failure stops neither the rest of its phase...
file_content "$HOME/same-phase.txt" $'ran\n'
# ...nor the phase that depends on it,
file_content "$HOME/dependent-phase.txt" $'ran\n'
# nor one that has nothing to do with it.
file_content "$HOME/independent-phase.txt" $'ran\n'

# A failed required step stops its own remaining items,
path_absent "$HOME/after-required-failure.txt"
# lets the rest of its phase run (the phase did not ask to stop),
file_content "$HOME/required-phase.txt" $'ran\n'
# and blocks what depends on that phase, however indirectly.
path_absent "$HOME/blocked-phase.txt"
path_absent "$HOME/transitively-blocked-phase.txt"

# A strict phase ends at its first failure.
path_absent "$HOME/strict-phase.txt"
