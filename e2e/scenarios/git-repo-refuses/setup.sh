# CachyOS ships git; Arch's base image does not, and this scenario is about
# what Fluxion does with git, not about installing it.
sudo pacman -S --needed --noconfirm git >/dev/null
v300=1ff32085b2b30956fbab58b1520d84d95f18d48d
tpm=https://github.com/tmux-plugins/tpm.git
base="$HOME/e2e-repos"

mkdir -p "$base/not-a-repo"
echo precious > "$base/not-a-repo/notes.txt"

git init --quiet "$base/dirty"
git -C "$base/dirty" remote add origin "$tpm"
git -C "$base/dirty" fetch --quiet --depth 1 origin "$v300"
git -C "$base/dirty" checkout --quiet --detach FETCH_HEAD
echo '# my local hack' >> "$base/dirty/tpm"

git init --quiet "$base/other-origin"
git -C "$base/other-origin" remote add origin https://example.com/someone/else.git
git -C "$base/other-origin" -c user.name=e2e -c user.email=e2e@example.test commit --quiet --allow-empty -m mine
