# CachyOS ships git; Arch's base image does not, and this scenario is about
# what Fluxion does with git, not about installing it.
sudo pacman -S --needed --noconfirm git >/dev/null
v300=1ff32085b2b30956fbab58b1520d84d95f18d48d
tpm=https://github.com/tmux-plugins/tpm.git

path_absent "$HOME/.tmux"
mkdir -p "$HOME/e2e-repos/empty-dir"

git init --quiet "$HOME/e2e-repos/older"
git -C "$HOME/e2e-repos/older" remote add origin "$tpm"
git -C "$HOME/e2e-repos/older" fetch --quiet --depth 1 origin "$v300"
git -C "$HOME/e2e-repos/older" checkout --quiet --detach FETCH_HEAD
# Something of the user's own that a converge must not remove.
echo mine > "$HOME/e2e-repos/older/untracked-note.txt"
equals "the older checkout starts at v3.0.0" "$(git -C "$HOME/e2e-repos/older" rev-parse HEAD)" "$v300"

git init --quiet "$HOME/e2e-repos/interrupted"
git -C "$HOME/e2e-repos/interrupted" remote add origin "$tpm"
cmd_fails "the interrupted clone has no HEAD" git -C "$HOME/e2e-repos/interrupted" rev-parse --verify HEAD
