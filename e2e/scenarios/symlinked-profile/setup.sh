# What a dotfile manager leaves behind: the default profile location is a
# link into a checkout somewhere else.
mkdir -p "$HOME/.config/fluxion"
ln -s "$E2E_SCENARIO_DIR/profile.yaml" "$HOME/.config/fluxion/default.yaml"
ln -s /nonexistent/profile.yaml "$HOME/.config/fluxion/dangling.yaml"
