enabled() { systemctl "${@:2}" is-enabled "$1" || true; }
active() { systemctl "${@:2}" is-active "$1" || true; }

check() {
  unit_enabled e2e-on.service
  unit_active e2e-on.service
  equals "e2e-off is disabled" "$(enabled e2e-off.service)" "disabled"
  equals "e2e-off is stopped" "$(active e2e-off.service)" "inactive"
  equals "e2e-masked is masked" "$(enabled e2e-masked.service)" "masked"
  equals "e2e-masked is stopped" "$(active e2e-masked.service)" "inactive"
  equals "e2e-unmasked is enabled" "$(enabled e2e-unmasked.service)" "enabled"
  equals "the bare timer is enabled" "$(enabled e2e-bare.timer)" "enabled"
  equals "the user unit is enabled" "$(enabled e2e-user.service --user)" "enabled"
  equals "the user unit is running" "$(active e2e-user.service --user)" "active"
  # The user unit belongs to the user: nothing about it may need root.
  file_owner "$HOME/.config/systemd/user/default.target.wants/e2e-user.service" tester:tester
}
check

[[ "$E2E_STAGE" == final ]] || exit 0

status_of() {
  fluxion status -c "$E2E_PROFILE" --format json |
    jq -r --arg key "$1" '.items[] | select(.key == $key) | "\(.status): \(.detail)"'
}

sudo systemctl stop e2e-on.service
sudo systemctl enable e2e-off.service
sudo systemctl unmask e2e-masked.service
sudo systemctl mask e2e-unmasked.service
systemctl --user disable --now e2e-user.service

equals "a stopped unit is reported" "$(status_of e2e-on.service)" "missing: drifted: inactive, want started"
equals "a re-enabled unit is reported" "$(status_of e2e-off.service)" "missing: drifted: enabled, want disabled"
equals "a lifted mask is reported" "$(status_of e2e-masked.service)" "missing: drifted: disabled, want masked"
equals "a new mask is reported" "$(status_of e2e-unmasked.service)" "missing: drifted: masked, want enabled"
equals "a disabled user unit is reported" "$(status_of e2e-user.service)" "missing: drifted: disabled, want enabled"
equals "an untouched unit is not" "$(status_of e2e-bare.timer)" "installed: installed (probe: enabled)"

cmd_ok "apply heals the drift" fluxion apply -c "$E2E_PROFILE"
check
equals "status is clean again" \
  "$(fluxion status -c "$E2E_PROFILE" --format json | jq '.summary.missing + .summary.unknown')" "0"
