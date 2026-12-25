# CachyOS ships git; Arch's base image does not, and this scenario is about
# what Fluxion does with git, not about installing it.
sudo pacman -S --needed --noconfirm git >/dev/null
path_absent "$HOME/.gitconfig"
path_absent /etc/gitconfig
