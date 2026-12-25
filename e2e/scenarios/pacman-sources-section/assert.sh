equals "spec.sources.pacman configured the repository" \
  "$(pacman-conf --repo-list | grep -cx fluxion-e2e)" "1"
pkg_installed fluxion-e2e-hello
