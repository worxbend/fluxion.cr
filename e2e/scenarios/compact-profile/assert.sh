file_exists "$HOME/compact/marker"
file_exists "$HOME/compact/named"
path_absent "$HOME/compact/off"

# The golden check: short and long are one plan, byte for byte.
short="$(fluxion plan -c "$E2E_PROFILE" --format json)"
long="$(fluxion plan -c long.yaml --format json)"
equals "the compact profile plans exactly what the long form plans" "$short" "$long"

equals "unnamed steps are named <phase>-<kind>" \
  "$(jq -r '[.phases[].steps[].name] | join(" ")' <<<"$short")" "default-commands default-assert named"
equals "the target was inferred from the host" "$(jq -r .target <<<"$short")" "arch"

# `render` shows the long form the short one stands for.
fluxion render -c "$E2E_PROFILE" >"$HOME/rendered.yaml"
file_contains "$HOME/rendered.yaml" '^  phases:$'
file_contains "$HOME/rendered.yaml" '^ *- name: default$'
file_contains "$HOME/rendered.yaml" '^ *- name: default-commands$'
file_contains "$HOME/rendered.yaml" '^ +kind: assert$'
file_lacks "$HOME/rendered.yaml" '^  steps:'
equals "the rendered profile plans the same" "$(fluxion plan -c "$HOME/rendered.yaml" --format json)" "$short"
