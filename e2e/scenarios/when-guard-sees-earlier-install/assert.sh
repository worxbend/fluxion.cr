pkg_installed tree
file_contains "$HOME/tree-version.txt" 'tree'
file_content "$HOME/phase-guarded.txt" $'ran\n'
path_absent "$HOME/never.txt"
