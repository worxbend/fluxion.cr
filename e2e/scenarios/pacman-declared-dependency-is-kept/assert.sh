pkg_absent fluxion-e2e-app
# A package the profile declares is not an orphan, whatever brought it onto
# the machine: it is marked as explicitly installed, and so it stays.
pkg_installed fluxion-e2e-lib
cmd_ok "the library is recorded as explicitly installed" pacman -Qqe fluxion-e2e-lib
# Marked, not installed again: the package is in no repository this machine
# has, and did not need to be.
output_contains apply 'pacman -D --asexplicit fluxion-e2e-lib|fluxion-e2e-lib \.\.\. .*ok'
