# Nothing of this is in the image, or the assertions below prove nothing.
path_absent "$HOME/.apps"
path_absent /usr/local/bin/nvim
path_absent /usr/bin/nvim
cmd_fails "no binstaller on PATH" command -v binstaller
path_absent "$HOME/.cache/fluxion"
