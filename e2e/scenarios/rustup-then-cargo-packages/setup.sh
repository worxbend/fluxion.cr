# `cargo install` links what it builds with the system's C compiler. CachyOS
# ships one; Arch's base image does not.
sudo pacman -S --needed --noconfirm gcc >/dev/null
# Nothing of Rust is here to begin with, on PATH or off it.
cmd_fails "cargo is not on PATH" command -v cargo
path_absent "$HOME/.cargo"
path_absent "$HOME/.rustup"
