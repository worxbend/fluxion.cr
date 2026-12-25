# Nothing of Rust is here to begin with, on PATH or off it.
cmd_fails "cargo is not on PATH" command -v cargo
path_absent "$HOME/.cargo"
path_absent "$HOME/.rustup"
