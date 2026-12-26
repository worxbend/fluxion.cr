config="$HOME/.config/fluxion/examples"

cmd_ok "binstaller installed lazygit" "$HOME/.apps/lazygit/bin/lazygit" --version
# The script the example names is shipped, and ran with its arguments.
file_contains "$config/post-install.stamp" '^packages installed 20[0-9-]+T[0-9:]+Z$'
file_content "$config/starship.toml" $'add_newline = false\ncommand_timeout = 1000\n'
dir_exists "$HOME/.local/bin"
equals "the git setting was made" "$(git -C / config --global pull.rebase)" "false"
