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
