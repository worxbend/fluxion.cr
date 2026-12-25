pkg_installed tree
# Neither form of "upgrade" is something state can call done.
state_lacks pacman e2e-system-update
state_lacks 'action[0]' e2e-system-update
state_has tree e2e-system-update
