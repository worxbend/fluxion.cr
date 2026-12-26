# The example installs git in its `packages` phase, which this scenario leaves
# out. CachyOS ships git; Arch's base image does not.
sudo pacman -S --needed --noconfirm git >/dev/null
