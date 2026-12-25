shopt -s nullglob
count=0
for example in /repo/examples/*.yaml /repo/examples/registry/profiles/*.yaml; do
  count=$((count + 1))
  cmd_ok "validate ${example#/repo/}" fluxion validate -c "$example"
done
if ((count >= 9)); then ok "checked $count examples"; else fail "only $count examples found"; fi

# The Arch example is the one this host should be able to run as it stands.
out="$(fluxion validate -c /repo/examples/workstation-arch.yaml 2>&1)"
if grep -q '^warning' <<<"$out"; then fail "workstation-arch.yaml has warnings: $out"; else ok "workstation-arch.yaml is clean"; fi
