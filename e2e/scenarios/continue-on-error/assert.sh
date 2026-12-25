# The batch failed, so each package got its own transaction: the two real
# ones are installed and recorded, the bad one is neither.
pkg_installed tree bc
pkg_absent fluxion-e2e-no-such-package
state_has tree
state_has bc
state_lacks fluxion-e2e-no-such-package

# continueOnError carried the phase on past the failed step...
file_content "$HOME/same-phase.txt" $'ran\n'
# ...but a phase that depends on the failed one is blocked,
path_absent "$HOME/dependent-phase.txt"
# while one that does not depend on it still runs.
file_content "$HOME/independent-phase.txt" $'ran\n'
