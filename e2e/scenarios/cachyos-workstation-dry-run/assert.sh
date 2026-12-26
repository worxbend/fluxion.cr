files="$HOME/.system-bootstrap/.files"

# Every part the profile includes is in the plan, in the order the parts are
# listed: a phase runs where it is declared once what it depends on has run.
phases="$(grep -oE '^\[(PHASE|SKIP)\] [a-z-]+' "$E2E_OUT/dry-run.out" | tr '\n' ' ')"
equals "the phases, in the order they would run" "$phases" \
  "[PHASE] system [PHASE] packages [SKIP] aur [PHASE] shell [PHASE] toolchains [PHASE] dev-tools [PHASE] binaries [PHASE] fonts [PHASE] apps [PHASE] dotfiles [PHASE] tmux [PHASE] session "

# The delegated tools were asked for their own plans, from the checkout.
output_contains dry-run "tools: 12"
output_contains dry-run "sudo risk: YES - 5 sudo symlink command"
output_contains dry-run "Would create symlink ~/.zshrc -> $files/.zshrc"
output_contains dry-run "Would create symlink ~/system-update.sh -> $files/arch/arch-system-update.sh"

# Installers are shown as what they are: a download, a digest, an interpreter.
output_contains dry-run 'download https://raw.githubusercontent.com/rust-lang/rustup/1\.29\.4/rustup-init\.sh verify ebecdaf4'
output_contains dry-run 'Miniforge3-26\.11\.0-0-Linux-x86_64\.sh verify 40056e9f.* run bash -b -p /home/tester/\.miniforge3'
output_contains dry-run 'download https://dl\.flathub\.org/repo/flathub\.flatpakrepo verify 3371dd25'

# parts/container.yaml applies here: no NTP, and the daemons enabled only.
output_contains dry-run 'sudo timedatectl set-local-rtc 0'
output_lacks dry-run 'set-ntp'
output_contains dry-run 'sudo systemctl enable docker\.service --system'
output_lacks dry-run 'systemctl (start|enable --now)'

# hosts/e2e.yaml applies here, in both directions.
output_contains dry-run 'flatpak install --system --noninteractive -y flathub com\.obsproject\.Studio\.Plugin\.Shaderfilter'
output_lacks dry-run 'com\.google\.Chrome'

# The last phase says what it will ask for.
output_contains dry-run 'Log out and back in to get zsh as the login shell'

path_absent "$HOME/.cargo"
path_absent "$HOME/.oh-my-zsh"
path_absent "$HOME/.zshrc"
path_absent "$HOME/.local/bin"
path_absent "$HOME/.cache/fluxion"
