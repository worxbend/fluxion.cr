# git as well: CachyOS ships it, Arch's base image does not.
sudo pacman -S --needed --noconfirm zsh git >/dev/null
path_absent "$HOME/.oh-my-zsh"

# The dotfiles got here first: ~/.zshrc is a symlink to the user's own file.
mkdir -p "$HOME/dotfiles"
cp zshrc "$HOME/dotfiles/zshrc"
ln -s "$HOME/dotfiles/zshrc" "$HOME/.zshrc"

# One plugin was cloned by hand long ago and sits at an older commit.
old="$HOME/.zsh-custom/plugins/zsh-syntax-highlighting"
git clone --quiet --depth 3 https://github.com/zsh-users/zsh-syntax-highlighting.git "$old"
git -C "$old" checkout --quiet --detach HEAD~2
equals "the hand-made clone is not at the pinned commit" \
  "$(git -C "$old" rev-parse HEAD | grep -c 0c549153c86faeac6078497c9c34a4abb11da001)" "0"
