path_absent "$HOME/.local/bin"
path_absent "$HOME/.e2e-sdk"
cmd_fails "e2e-tool is not on PATH" command -v e2e-tool
