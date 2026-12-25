# The three shells the scripts are for. bash is the image's own.
sudo pacman -S --needed --noconfirm zsh fish >/dev/null 2>&1
cmd_ok "zsh is installed" zsh --version
cmd_ok "fish is installed" fish --version
