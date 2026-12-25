cmd_fails "systemd is not running in this container" test -d /run/systemd/system

sudo tee /etc/systemd/system/e2e-offline.service >/dev/null <<'UNIT'
[Service]
ExecStart=/usr/bin/sleep infinity

[Install]
WantedBy=multi-user.target
UNIT
mkdir -p "$HOME/.config/systemd/user"
cat > "$HOME/.config/systemd/user/e2e-offline-user.service" <<'UNIT'
[Service]
ExecStart=/usr/bin/sleep infinity

[Install]
WantedBy=default.target
UNIT
