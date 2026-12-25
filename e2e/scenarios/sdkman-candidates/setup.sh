# SDKMAN's installer and `sdk install` unpack archives with these.
sudo pacman -S --needed --noconfirm zip unzip >/dev/null
path_absent "$HOME/.sdkman"

cp profile.template.yaml "$HOME/sdkman-profile.yaml"

# The placeholder digest is refused by a run, with both values named...
if fluxion apply --no-tui -c "$HOME/sdkman-profile.yaml" --phase sdkman > "$HOME/unpinned-apply.out" 2>&1; then
  fail "apply ran an installer whose digest did not match"
else
  ok "apply refused the installer whose digest did not match"
fi
file_contains "$HOME/unpinned-apply.out" 'is not the one this profile pinned'
file_contains "$HOME/unpinned-apply.out" 'pinned sha256: 0{64}'
file_contains "$HOME/unpinned-apply.out" 'served sha256: [0-9a-f]{64}'
file_contains "$HOME/unpinned-apply.out" 'fluxion pin'
path_absent "$HOME/.sdkman"
rm -rf "$HOME/.local/share/fluxion"

# ...`fluxion pin` reports the change and exits non-zero without touching the file...
cmd_fails "pin reports an out-of-date pin" fluxion pin -c "$HOME/sdkman-profile.yaml"
file_contains "$HOME/sdkman-profile.yaml" 'sha256: "0{64}"'

# ...and `--write` re-pins it.
cmd_ok "pin --write" fluxion pin -c "$HOME/sdkman-profile.yaml" --write
file_lacks "$HOME/sdkman-profile.yaml" '0{64}'
file_contains "$HOME/sdkman-profile.yaml" 'sha256: "[0-9a-f]{64}"'
file_contains "$HOME/sdkman-profile.yaml" '# get.sdkman.io serves a script'
cmd_ok "pin is now current" fluxion pin -c "$HOME/sdkman-profile.yaml"

# A bare URL prints the digest to paste into a new step.
equals "pin URL prints the digest that was written" \
  "$(fluxion pin 'https://get.sdkman.io?rcupdate=false' | sed -n 's/^sha256: //p')" \
  "$(sed -n 's/^ *sha256: "\(.*\)"$/\1/p' "$HOME/sdkman-profile.yaml")"
