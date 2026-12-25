unit_enabled e2e-written.service
unit_active e2e-written.service
equals "the user unit is enabled" "$(systemctl --user is-enabled e2e-written-user.service || true)" "enabled"
equals "the user unit is running" "$(systemctl --user is-active e2e-written-user.service || true)" "active"
file_owner "$HOME/.config/systemd/user" tester:tester
