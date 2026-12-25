# Found by name, through a login shell and through a bare argv alike.
file_content "$HOME/tool.out" $'e2e-tool 1.0\n'
# The declared directory was on PATH and the declared variable was set.
file_content "$HOME/sdk.out" "e2e-sdk at $HOME/.e2e-sdk"$'\n'
