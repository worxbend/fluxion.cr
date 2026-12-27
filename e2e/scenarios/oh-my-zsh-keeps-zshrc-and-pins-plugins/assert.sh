file_exists "$HOME/.oh-my-zsh/oh-my-zsh.sh"
# The pin is on the installer; what it checks out is upstream's branch.
equals "oh-my-zsh is a checkout of upstream" \
  "$(git -C "$HOME/.oh-my-zsh" remote get-url origin)" "https://github.com/ohmyzsh/ohmyzsh.git"
equals "oh-my-zsh is on upstream's branch, not a detached commit" \
  "$(git -C "$HOME/.oh-my-zsh" symbolic-ref --short HEAD)" "master"

# ~/.zshrc is still the user's symlink, with the user's content.
symlink_to "$HOME/.zshrc" "$HOME/dotfiles/zshrc"
file_contains "$HOME/.zshrc" '^# e2e-dotfiles-zshrc'
path_absent "$HOME/.zshrc.pre-oh-my-zsh"

# The login shell was not changed behind the profile's back.
equals "login shell" "$(getent passwd tester | cut -d: -f7)" "/bin/bash"

# Plugins and the theme are where this zshrc's ZSH_CUSTOM looks, at exactly the
# pinned commit — including the one that was already cloned at another.
custom="$HOME/.zsh-custom"
equals "zsh-autosuggestions commit" \
  "$(git -C "$custom/plugins/zsh-autosuggestions" rev-parse HEAD)" "85919cd1ffa7d2d5412f6d3fe437ebdbeeec4fc5"
equals "zsh-syntax-highlighting commit" \
  "$(git -C "$custom/plugins/zsh-syntax-highlighting" rev-parse HEAD)" "0c549153c86faeac6078497c9c34a4abb11da001"
equals "typewritten commit" \
  "$(git -C "$custom/themes/typewritten" rev-parse HEAD)" "06f8575e24792b2a9cd9539e39b537801ec1b4c0"

# And an interactive zsh loads them from the user's own zshrc.
cmd_ok "zsh loads the plugins" zsh -ic 'typeset -f _zsh_autosuggest_start >/dev/null && typeset -f _zsh_highlight >/dev/null'
