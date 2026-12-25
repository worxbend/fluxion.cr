pkg_installed tree bc lsof
cmd_ok "tree runs" tree --version
equals "bc computes" "$(echo "6*7" | bc)" "42"
state_has tree
state_has bc
state_has lsof

if [[ "$E2E_STAGE" == apply ]]; then
  # One transaction for the whole list, not one per package.
  equals "one pacman transaction installed all three" \
    "$(grep -c '\[ALPM\] transaction completed' /var/log/pacman.log)" "1"
fi
