sudo pacman -S --needed --noconfirm git >/dev/null
# From /: the scenario directory is inside a worktree whose .git points
# outside the container, and git looks there even for --global.
cd /
# A key that ended up with two values: a hand edit, or a tool that appends.
git config --global --add credential.helper cache
git config --global --add credential.helper "cache --timeout=60"
# Two values, and the last one happens to be the wanted one.
git config --global --add user.email old@example.invalid
git config --global --add user.email e2e@example.invalid
cmd_fails "git refuses to set a key that has several values" git config --global credential.helper store
