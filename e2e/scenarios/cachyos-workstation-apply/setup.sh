# The checkout the profile's `bootstrap` variable points at. The fixture has
# the owner's dotbot configs and binstaller profile as they are, a font list
# cut to three families, and stand-ins for the files the configs link.
cp -R /repo/e2e/fixtures/system-bootstrap "$HOME/.system-bootstrap"

# A CachyOS desktop install has NetworkManager; the image is a bare base.
# The profile only enables the unit, as the script it replaces does.
as_root pacman -S --needed --noconfirm networkmanager >/dev/null

# The Arch dotbot overlay sets GNOME keybindings. gsettings needs a session
# bus, which a container has not got; this records what it was asked for.
as_root install -m 0755 "$E2E_SCENARIO_DIR/gsettings-stub.sh" /usr/local/bin/gsettings

# The starting point the assertions are measured against.
pkg_absent zsh tmux flatpak docker libvirt go starship
equals "bash is the login shell" "$(getent passwd "$(id -un)" | cut -d: -f7)" "/bin/bash"
path_absent "$HOME/.cargo"
path_absent "$HOME/.oh-my-zsh"
path_absent "$HOME/.zshrc"
path_absent "$HOME/.apps"
