# The links were made before the shell directives failed.
symlink_to "$HOME/system-update.sh" "$HOME/system-bootstrap/.files/arch/arch-system-update.sh"
# The three commands that are valid sh ran; the three loops did not.
equals "only the plain gsettings calls ran" "$(wc -l <"$HOME/.local/state/e2e-gsettings.log")" "3"
# A failed step is not recorded as done.
state_lacks "$HOME/system-bootstrap/.files/arch/install.conf.yaml"
