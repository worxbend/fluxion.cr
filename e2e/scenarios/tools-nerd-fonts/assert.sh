fonts="$HOME/.local/share/fonts/NerdFonts"

# The dry run showed the installer's own plan: each family, where from, where to.
output_contains dry-run "Would install NerdFontsSymbolsOnly from https://github.com/ryanoasis/nerd-fonts/releases/latest/download/NerdFontsSymbolsOnly.zip into $fonts/NerdFontsSymbolsOnly"
output_contains dry-run "Would install ShareTechMono from .* into $fonts/ShareTechMono"
output_contains dry-run "Would refresh font cache for $fonts"

file_exists "$HOME/.cache/fluxion/tools/nerd-fonts-installer/v1.0.7/nerd-fonts-installer"

# `destination: ~/.local/share/fonts/NerdFonts`, one directory per family.
file_exists "$fonts/NerdFontsSymbolsOnly/SymbolsNerdFont-Regular.ttf"
file_exists "$fonts/NerdFontsSymbolsOnly/SymbolsNerdFontMono-Regular.ttf"
cmd_ok "ShareTechMono has font files" bash -c "ls '$fonts'/ShareTechMono/*.ttf"

if [[ "$E2E_STAGE" == apply ]]; then
  # `refresh_font_cache: true`: the installer ran fc-cache, which is what
  # creates this directory. Checked before fc-list below, which would too.
  cmd_ok "fc-cache wrote the user font cache" bash -c "ls '$HOME'/.cache/fontconfig/* >/dev/null"
fi
cmd_ok "fontconfig lists the symbols font" bash -c "fc-list | grep -q 'Symbols Nerd Font'"

state_has "$E2E_SCENARIO_DIR/nerd-fonts.yaml"

[[ "$E2E_STAGE" == final ]] || exit 0

# A family that went missing is drift, and the next apply puts it back.
work="$(mktemp -d)"
cp "$E2E_SCENARIO_DIR/profile.yaml" "$E2E_SCENARIO_DIR/nerd-fonts.yaml" "$work/"
# `--re-probe` asks the host and ignores what state remembers, which is what a
# plain `fluxion apply` is to do by default (wp/core); drop the flag then.
converge() { (cd "$work" && fluxion apply -c profile.yaml --re-probe 2>&1); }
report() { (cd "$work" && fluxion status -c profile.yaml --format json 2>/dev/null) | jq -r '.items[0].status'; }

rm -r "$fonts/ShareTechMono"
equals "status notices the removed family" "$(report)" "missing"
out="$(converge)" ||
  fail "apply to restore the family failed: $out"
cmd_ok "ShareTechMono is back" bash -c "ls '$fonts'/ShareTechMono/*.ttf"
equals "status is clean after the repair" "$(report)" "installed"

# Adding a family to the config re-runs the step.
printf '  - Hermit\n' >>"$work/nerd-fonts.yaml"
out="$(converge)" ||
  fail "apply after adding a family failed: $out"
cmd_ok "the added family is installed" bash -c "ls '$fonts'/Hermit/*.otf"
