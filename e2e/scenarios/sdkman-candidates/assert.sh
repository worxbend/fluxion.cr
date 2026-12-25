file_exists "$HOME/.sdkman/bin/sdkman-init.sh"
# An unpinned candidate has a default version.
dir_exists "$HOME/.sdkman/candidates/maven/current/bin"
# Both pinned versions are there; the second one's prompt was answered.
dir_exists "$HOME/.sdkman/candidates/ant/1.10.14"
dir_exists "$HOME/.sdkman/candidates/ant/1.10.13"
# The last one listed is the default.
symlink_to "$HOME/.sdkman/candidates/ant/current" 1.10.13
# A later step found mvn by name, and saw SDKMAN's own variables.
file_content "$HOME/mvn-path.txt" "$HOME/.sdkman/candidates/maven/current/bin/mvn"$'\n'
file_content "$HOME/sdkman-dir.txt" "$HOME/.sdkman"$'\n'
# rcupdate=false in the URL was honoured: no shell profile was edited.
cmd_fails "the installer left the shell profiles alone" grep -qs sdkman "$HOME/.bashrc" "$HOME/.zshrc" "$HOME/.bash_profile"
