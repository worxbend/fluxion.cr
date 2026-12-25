# The provider was never named, so it stays.
pkg_installed fluxion-e2e-provider
equals "what was left of the group is gone" "$(pacman -Qgq fluxion-e2e-group 2>/dev/null)" ""
pkg_absent fluxion-e2e-member-a fluxion-e2e-plain

if [[ "$E2E_STAGE" == apply ]]; then
  equals "two packages were removed" "$(grep -c '\[ALPM\] removed ' /var/log/pacman.log)" "2"
fi
