# An item key is the destination as the profile writes it, tilde and all, so
# the quoted tildes below are meant literally.
# shellcheck disable=SC2088
v300=1ff32085b2b30956fbab58b1520d84d95f18d48d
v310=7bdb7ca33c9cc6440a600202b50142f401b6fe21
repos=("$HOME/.tmux/plugins/tpm" "$HOME/e2e-repos/older" "$HOME/e2e-repos/interrupted" "$HOME/e2e-repos/empty-dir")

check() {
  local repo
  for repo in "${repos[@]}"; do
    equals "$repo is at the pinned commit" "$(git -C "$repo" rev-parse HEAD 2>&1)" "$v310"
    equals "$repo has a clean worktree" "$(git -C "$repo" status --porcelain --untracked-files=no 2>&1)" ""
    equals "$repo points at the configured origin" "$(git -C "$repo" remote get-url origin 2>&1)" "https://github.com/tmux-plugins/tpm.git"
    file_exists "$repo/tpm"
  done
  equals "depth: 1 gives a shallow clone" "$(git -C "$HOME/.tmux/plugins/tpm" rev-parse --is-shallow-repository)" "true"
  file_content "$HOME/e2e-repos/older/untracked-note.txt" $'mine\n'
  equals "nothing staged is left beside the checkouts" \
    "$(find "$HOME/.tmux/plugins" "$HOME/e2e-repos" -maxdepth 1 -name '*.fluxion-*' | wc -l)" "0"
}
check

[[ "$E2E_STAGE" == final ]] || exit 0

status_of() {
  fluxion status -c "$E2E_PROFILE" --format json |
    jq -r --arg key "$1" '.items[] | select(.key == $key) | "\(.status): \(.detail)"'
}

# Someone checks out another commit in one, and deletes another outright.
tpm="$HOME/.tmux/plugins/tpm"
git -C "$tpm" fetch --quiet --depth 1 origin "$v300"
git -C "$tpm" checkout --quiet --detach FETCH_HEAD
rm -rf "$HOME/e2e-repos/empty-dir"

equals "a moved HEAD is reported" "$(status_of '~/.tmux/plugins/tpm')" "missing: drifted: at 1ff3208, want 7bdb7ca"
equals "a deleted checkout is reported" "$(status_of '~/e2e-repos/empty-dir')" "missing: not installed"
equals "an untouched checkout is not" "$(status_of '~/e2e-repos/older')" "installed: installed (probe: 7bdb7ca)"

cmd_ok "apply heals the drift" fluxion apply -c "$E2E_PROFILE"
check
equals "status is clean again" \
  "$(fluxion status -c "$E2E_PROFILE" --format json | jq '.summary.missing + .summary.unknown')" "0"
