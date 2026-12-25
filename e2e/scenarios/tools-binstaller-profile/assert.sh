apps="$HOME/.apps"

# The dry run showed binstaller's own plan, not just a command line — and
# said which symlinks need root before anything asked for it.
output_contains dry-run 'binstaller plan'
output_contains dry-run 'tools: 4'
output_contains dry-run 'sudo risk: YES - 5 sudo symlink'
output_contains dry-run "\[sudo risk\] sudo ln -sfn '$apps/neovim/bin/nvim' '/usr/local/bin/nvim'"
output_contains dry-run "$apps/lazygit/bin/lazygit mode 0755"

# binstaller came from the pinned release, verified, into Fluxion's cache.
file_exists "$HOME/.cache/fluxion/tools/binstaller/v0.5.0/binstaller"

# Every tool runs, at the version the profile pins.
cmd_ok "kind runs" "$apps/kind/bin/kind" version
equals "kind is the pinned release" "$("$apps/kind/bin/kind" version | grep -o 'v0\.31\.0')" "v0.31.0"
equals "lazygit is the pinned release" "$("$apps/lazygit/bin/lazygit" --version | grep -o 'version=0\.61\.0')" "version=0.61.0"
equals "dotbot is the pinned release" "$("$apps/dotbot/bin/dotbot" --version)" "Dotbot-Go version 0.4.2"
cmd_ok "nvim runs" "$apps/neovim/bin/nvim" --version

# Symlinks: the local ones, and the ones binstaller needs sudo for
# (policy.allowSudoSymlinks).
symlink_to "$apps/lazygit/bin/lzg" "$apps/lazygit/bin/lazygit"
symlink_to "$apps/neovim/bin/vim" "$apps/neovim/bin/nvim"
for link in /usr/local/bin/nvim /usr/local/bin/neovim /usr/local/bin/vim /usr/bin/nvim /usr/bin/neovim; do
  symlink_to "$link" "$apps/neovim/bin/nvim"
  equals "$link is root's" "$(stat -c %U "$link")" "root"
done
cmd_ok "nvim is on PATH through the sudo symlink" nvim --version

state_has "$E2E_SCENARIO_DIR/binstaller.yaml"

[[ "$E2E_STAGE" == final ]] || exit 0

# --- beyond the standard stages ----------------------------------------------
# The profile is copied somewhere writable so its binstaller config can be
# edited; the state belongs to metadata.name, so it is the same profile.
work="$(mktemp -d)"
cp "$E2E_SCENARIO_DIR/profile.yaml" "$E2E_SCENARIO_DIR/binstaller.yaml" "$work/"
# `--re-probe` asks the host and ignores what state remembers, which is what a
# plain `fluxion apply` is to do by default (wp/core); drop the flag then.
converge() { (cd "$work" && fluxion apply -c profile.yaml --re-probe 2>&1); }
report() { (cd "$work" && fluxion status -c profile.yaml --format json 2>/dev/null) | jq -r '.items[0].status'; }

# A machine that already has everything — set up by the scripts this profile
# replaces, say — and a state file that has never heard of it: nothing runs.
out="$(converge)" || fail "apply on an already-provisioned host failed: $out"
grep -q '^Summary: 0 ok · 0 failed · 1 skipped' <<<"$out" || fail "an already-provisioned host was not left alone: $out"

# The first edit to the binstaller config after that still takes effect, even
# though every binary of the old version is in place: the probe sees
# presence, not versions.
sed -i 's/lazygit: "0.61.0"/lazygit: "0.60.0"/' "$work/binstaller.yaml"
out="$(converge)" || fail "apply after the version change failed: $out"
equals "lazygit moved to the newly pinned release" \
  "$("$apps/lazygit/bin/lazygit" --version | grep -o 'version=0\.60\.0')" "version=0.60.0"

# A missing binary is drift: status says so, and the next apply repairs it.
rm "$apps/kind/bin/kind"
equals "status notices the removed binary" "$(report)" "missing"
out="$(converge)" || fail "apply to repair the removed binary failed: $out"
cmd_ok "kind is back" "$apps/kind/bin/kind" version
equals "status is clean after the repair" "$(report)" "installed"

# A sudo symlink pointing somewhere else is drift too.
sudo ln -sfn /usr/bin/true /usr/local/bin/vim
equals "status notices the re-pointed sudo symlink" "$(report)" "missing"
out="$(converge)" || fail "apply to repair the symlink failed: $out"
symlink_to /usr/local/bin/vim "$apps/neovim/bin/nvim"
