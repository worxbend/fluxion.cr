file_exists "$HOME/.local/bin/e2e-tool"
# The guarded step ran in the same apply that installed the tool it asks for.
file_exists "$HOME/guard-held.txt"
