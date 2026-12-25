pkg_installed fluxion-e2e-hello fluxion-e2e-world
equals "the current version was installed" "$(fluxion-e2e-hello)" "fluxion-e2e-hello 2"
# Refreshed and upgraded together, never refreshed alone: what was already
# installed moved to the mirror's version in the same transaction.
equals "the installed package was upgraded with it" \
  "$(fluxion-e2e-installed)" "fluxion-e2e-installed 2"
file_lacks /var/log/pacman.log "Running '[^ ]*pacman -Sy( --noconfirm)?'"
if [[ "$E2E_STAGE" == apply ]]; then
  equals "one transaction installed both and upgraded the third" \
    "$(grep -c '\[ALPM\] transaction completed' /var/log/pacman.log)" "2"
fi
