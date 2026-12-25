# binstaller's plan, for every tool in the file.
output_contains dry-run 'tools: 12'
for tool in yazi zig minikube xplr kind zellij kubectl neovide neovim lazygit jujutsu dotbot; do
  output_contains dry-run "^ +\| +[0-9]+\. $tool$|^ +[0-9]+\. $tool$"
done
output_contains dry-run 'sudo risk: YES - 5 sudo symlink'
# kubectl's version comes from dl.k8s.io/release/stable.txt; the plan resolved it.
output_contains dry-run 'https://dl.k8s.io/release/v[0-9]+\.[0-9]+\.[0-9]+/bin/linux/amd64/kubectl'

# The font installer's plan, for every family.
equals "all 42 families are planned" "$(grep -c 'Would install .* into ' "$E2E_OUT/dry-run.out")" "42"

# Nothing was fetched into the cache to produce either plan.
path_absent "$HOME/.cache/fluxion"
path_absent "$HOME/.apps"
path_absent "$HOME/.local/share/fonts"
