# A unit of our own, so the scenario does not depend on what the distro ships.
sudo tee /etc/systemd/system/e2e-demo.service >/dev/null <<'UNIT'
[Unit]
Description=Fluxion e2e demo service

[Service]
ExecStart=/usr/bin/sleep infinity

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload

equals "the demo unit starts out disabled" "$(systemctl is-enabled e2e-demo.service || true)" "disabled"
equals "the demo unit starts out inactive" "$(systemctl is-active e2e-demo.service || true)" "inactive"
equals "the container starts in UTC" "$(timedatectl show -p Timezone --value)" "UTC"
