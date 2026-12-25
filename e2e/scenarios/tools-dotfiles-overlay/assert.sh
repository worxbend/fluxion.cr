files="$HOME/system-bootstrap/.files"

# The dry run is dotbot's own, per config, and says what force-linking will
# destroy before it does: the hand-written ~/.zshrc and the dead link.
output_contains dry-run "Would remove ~/.zshrc"
output_contains dry-run "Would create symlink ~/.zshrc -> $files/.zshrc"
output_contains dry-run "Would remove invalid link $HOME/.stale-dotfile"
output_contains dry-run "Would create symlink ~/.config/niri/config.kdl -> $files/.config/niri/config.kdl"
output_contains dry-run "Would create symlink ~/system-update.sh -> $files/arch/arch-system-update.sh"
output_contains dry-run "Would run command gsettings set org.gnome.mutter dynamic-workspaces false"

file_exists "$HOME/.cache/fluxion/tools/dotbot/v0.4.2/dotbot"

# Shared config: files, directories and nested paths, linked from .files/.
symlink_to "$HOME/.zshrc" "$files/.zshrc"
symlink_to "$HOME/.tmux.conf" "$files/.tmux.conf"
symlink_to "$HOME/.config/nvim" "$files/nvim"
symlink_to "$HOME/.config/alacritty/theme.toml" "$files/alacritty_theme.toml"
symlink_to "$HOME/.config/zellij/layouts/editor.kdl" "$files/.config/zellij/layouts/editor.kdl"
symlink_to "$HOME/.config/binstaller/config.yaml" "$files/.config/binstaller/config.yaml"
dir_exists "$HOME/Downloads"
dir_exists "$HOME/.vim/undo-history"
# `clean: ["~"]` removed the dead link into the dotfiles tree.
path_absent "$HOME/.stale-dotfile"

# Second shared config, same base directory.
symlink_to "$HOME/.config/niri/dms/colors.kdl" "$files/.config/niri/dms/colors.kdl"

# Arch overlay: links resolve from .files/arch/, including one that climbs out.
symlink_to "$HOME/system-update.sh" "$files/arch/arch-system-update.sh"
symlink_to "$HOME/.local/backgrounds" "$HOME/system-bootstrap/assets/arch-backgrounds"
# ... and its shell directives ran: 3 loops of 9, then 3 single settings.
log="$HOME/.local/state/e2e-gsettings.log"
file_contains "$log" "^set org.gnome.desktop.wm.keybindings move-to-workspace-9 \['<Super><Shift>9'\]$"
file_contains "$log" "^set org.gnome.desktop.wm.preferences num-workspaces 9$"

# The Fedora overlay is guarded by `when` and this is not Fedora.
path_absent "$HOME/.fedora-overlay-applied"

# One item per config, each recorded on its own.
state_has "$files/install.conf.yaml"
state_has "$files/niri.conf.yaml"
state_has "$files/arch/install.conf.yaml"

if [[ "$E2E_STAGE" == apply ]]; then
  equals "the overlay's shell directives ran once" "$(wc -l <"$log")" "30"
  exit 0
fi

# --- beyond the standard stages ----------------------------------------------
report() { fluxion status -c "$E2E_PROFILE" --format json 2>/dev/null | jq -r "[.items[] | select(.status != \"installed\") | .key] | join(\",\")"; }
# `--re-probe` asks the host and ignores what state remembers, which is what a
# plain `fluxion apply` is to do by default (wp/core); drop the flag then.
converge() { fluxion apply -c "$E2E_PROFILE" --re-probe 2>&1; }

# A link replaced by a regular file is drift in that one config, and only
# that config is re-applied.
rm "$HOME/.config/niri/config.kdl"
echo "edited in place" >"$HOME/.config/niri/config.kdl"
equals "status names the config whose link was replaced" "$(report)" "$files/niri.conf.yaml"
out="$(converge)" || fail "apply to repair the link failed: $out"
symlink_to "$HOME/.config/niri/config.kdl" "$files/.config/niri/config.kdl"
equals "only the drifted config ran" "$(grep -c '✔ ok' <<<"$out")" "1"
equals "status is clean after the repair" "$(report)" ""

# A new link in a config is picked up from the host, without help from state.
printf '    ~/.config/added-later: .hidden\n' >>"$files/niri.conf.yaml"
out="$(converge)" || fail "apply after adding a link failed: $out"
symlink_to "$HOME/.config/added-later" "$files/.hidden"
