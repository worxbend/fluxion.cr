# Units of our own, so nothing depends on what the distro ships.
unit() {
  sudo tee "/usr/lib/systemd/system/$1.service" >/dev/null <<UNIT
[Unit]
Description=Fluxion e2e $1

[Service]
ExecStart=/usr/bin/sleep infinity

[Install]
WantedBy=multi-user.target
UNIT
}
unit e2e-on
unit e2e-off
unit e2e-masked
unit e2e-unmasked
unit e2e-bare
sudo tee /usr/lib/systemd/system/e2e-bare.timer >/dev/null <<'UNIT'
[Timer]
OnCalendar=yearly

[Install]
WantedBy=timers.target
UNIT

mkdir -p "$HOME/.config/systemd/user"
cat > "$HOME/.config/systemd/user/e2e-user.service" <<'UNIT'
[Service]
ExecStart=/usr/bin/sleep infinity

[Install]
WantedBy=default.target
UNIT

sudo systemctl daemon-reload
systemctl --user daemon-reload

# The opposite of what the profile wants, for every unit.
sudo systemctl enable --now e2e-off.service
sudo systemctl start e2e-masked.service
sudo systemctl mask e2e-unmasked.service

equals "e2e-on starts out disabled" "$(systemctl is-enabled e2e-on.service || true)" "disabled"
equals "e2e-off starts out enabled" "$(systemctl is-enabled e2e-off.service || true)" "enabled"
equals "e2e-off starts out running" "$(systemctl is-active e2e-off.service || true)" "active"
equals "e2e-masked starts out running" "$(systemctl is-active e2e-masked.service || true)" "active"
equals "e2e-unmasked starts out masked" "$(systemctl is-enabled e2e-unmasked.service || true)" "masked"
equals "the user unit starts out disabled" "$(systemctl --user is-enabled e2e-user.service || true)" "disabled"
