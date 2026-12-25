work="$(mktemp -d)"

for target in auto fedora arch opensuse debian; do
  for preset in minimal developer desktop; do
    out="$work/$target-$preset.yaml"
    cmd_ok "generate --os $target --preset $preset" fluxion generate --os "$target" --preset "$preset" --output "$out"
    cmd_ok "validate the $target/$preset starter" fluxion validate -c "$out"
  done
done

# The Arch starters are for this host: no warnings either.
for preset in minimal developer desktop; do
  if fluxion validate -c "$work/arch-$preset.yaml" 2>&1 | grep -q '^warning'; then
    fail "arch/$preset starter validates with warnings"
  else
    ok "arch/$preset starter is clean"
  fi
done

# The desktop starter installs with flatpak from Flathub, and has to bring
# both: on a machine with neither, `doctor` failed it and `apply` failed its
# desktop phase. Nothing here has flatpak installed.
cmd_fails "the image has no flatpak" command -v flatpak
file_contains "$work/arch-desktop.yaml" '^ +- flatpak$'
file_contains "$work/arch-desktop.yaml" '^ +kind: flatpak-remote$'
cmd_ok "doctor passes the arch/desktop starter" fluxion doctor -c "$work/arch-desktop.yaml"
fluxion dry-run -c "$work/arch-desktop.yaml" >"$E2E_OUT/desktop-dry-run.out" 2>&1 || true
cmd_ok "its dry run adds the remote before installing from it" \
  grep -Eq 'flatpak remote-add .*flathub' "$E2E_OUT/desktop-dry-run.out"
