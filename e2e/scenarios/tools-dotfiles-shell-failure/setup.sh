cp -R "$E2E_SCENARIO_DIR/dotfiles" "$HOME/system-bootstrap"
# With gsettings present the only thing left to fail is the syntax.
sudo install -m 0755 "$E2E_SCENARIO_DIR/gsettings-stub.sh" /usr/local/bin/gsettings
