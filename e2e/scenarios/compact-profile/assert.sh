file_exists "$HOME/compact/marker"
file_exists "$HOME/compact/named"
path_absent "$HOME/compact/off"

# The golden check: short and long are one plan, byte for byte — but for the
# one field that says which file the plan was read from.
plan_of() { fluxion plan -c "$1" --format json | jq -S 'del(.configPath)'; }
short="$(plan_of "$E2E_PROFILE")"
long="$(plan_of long.yaml)"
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
equals "the rendered profile plans the same" "$(plan_of "$HOME/rendered.yaml")" "$short"
