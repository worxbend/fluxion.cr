# fc-cache is what `refresh_font_cache: true` runs; the image has no fontconfig.
sudo pacman -S --noconfirm --needed fontconfig >/dev/null
cmd_ok "fc-cache is available" command -v fc-cache
path_absent "$HOME/.local/share/fonts"
path_absent "$HOME/.cache/fontconfig"
cmd_fails "no installer on PATH" command -v nerd-fonts-installer
