if [[ "$E2E_STAGE" == apply ]]; then
  equals "nothing was installed after the failed upgrade" \
    "$(grep -c '\[ALPM\] installed fluxion-e2e-\(hello\|world\)' /var/log/pacman.log)" "0"
  equals "the system was not upgraded" "$(fluxion-e2e-installed)" "fluxion-e2e-installed 1"
  output_contains apply 'fluxion-e2e-installed-2-1 and fluxion-e2e-blocker-1-1 are in conflict'

  # Once the upgrade goes through, so does everything else.
  sudo pacman -Rdd --noconfirm fluxion-e2e-blocker >/dev/null
  sudo pacman -Syu --noconfirm >/dev/null
  fluxion_run after-upgrade apply -c "$E2E_PROFILE"
  exit_is after-upgrade 0
  pkg_installed fluxion-e2e-hello fluxion-e2e-world
fi
