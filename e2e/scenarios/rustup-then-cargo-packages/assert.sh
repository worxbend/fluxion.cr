file_exists "$HOME/.cargo/bin/rustup"
file_exists "$HOME/.cargo/bin/cargo"
file_exists "$HOME/.cargo/bin/cargo-binstall"
# The crate built from source, by a cargo that was never on the login PATH.
file_exists "$HOME/.cargo/bin/hexyl"
cmd_ok "hexyl runs" "$HOME/.cargo/bin/hexyl" --version
# The crate cargo-binstall downloaded.
file_exists "$HOME/.cargo/bin/sd"
cmd_ok "sd runs" "$HOME/.cargo/bin/sd" --version
# A later phase's command found cargo too.
file_contains "$HOME/cargo-version.txt" '^cargo [0-9]+\.'
# --no-modify-path was honoured: the run did not get its PATH from an rc file.
cmd_fails "rustup left the shell profile alone" grep -qs cargo "$HOME/.bashrc" "$HOME/.profile" "$HOME/.bash_profile"
