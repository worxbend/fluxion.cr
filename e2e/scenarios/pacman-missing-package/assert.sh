pkg_installed tree bc
state_has tree
state_has bc
state_lacks fluxion-e2e-no-such-package
# The good names are not blamed for the bad one.
output_lacks apply '(tree|bc).*(failed|target not found)'
