cp -R "$E2E_SCENARIO_DIR/dotfiles" "$HOME/system-bootstrap"
sudo install -m 0755 "$E2E_SCENARIO_DIR/gsettings-stub.sh" /usr/local/bin/gsettings

# What a machine that has been lived on looks like: a real ~/.zshrc where the
# link belongs, and a dead link left behind by a dotfile since deleted.
echo "# written by hand before the dotfiles existed" >"$HOME/.zshrc"
ln -s "$HOME/system-bootstrap/.files/removed-long-ago" "$HOME/.stale-dotfile"

path_absent "$HOME/.config/nvim"
path_absent "$HOME/system-update.sh"
cmd_fails "no dotbot on PATH" command -v dotbot
