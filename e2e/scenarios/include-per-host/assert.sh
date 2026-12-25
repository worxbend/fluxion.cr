file_exists "$HOME/included/base"
file_exists "$HOME/included/common"
file_exists "$HOME/included/this-host"
file_exists "$HOME/included/this-distro"
path_absent "$HOME/included/other-host"
path_absent "$HOME/included/other-distro"

# The host file's var replaced the profile's.
file_content "$HOME/included/owner" "$(cat /proc/sys/kernel/hostname)"

plan="$(fluxion plan --format json)"
equals "found through the default path, a symlink into the checkout" \
  "$(jq -r '[.phases[].steps[].name] | join(" ")' <<<"$plan")" "base owner common this-host this-distro"

# An optional include whose variable is not set is an error, not a skip:
# "this machine has no such file" and "the path could not be worked out"
# are different things.
checkout="$HOME/dotfiles/fluxion"
# shellcheck disable=SC2016
sed 's|    - ./common.yaml|    - {path: "./roles/${env.FLUXION_E2E_NO_SUCH_ROLE}.yaml", optional: true}|' \
  "$checkout/workstation.yaml" >"$checkout/by-role.yaml"
out="$(fluxion validate -c "$checkout/by-role.yaml" 2>&1)" && code=0 || code=$?
equals "an include path with an unset variable is refused" "$code" "3"
# shellcheck disable=SC2016
if grep -q 'spec\.include\[0\]\.path: references unresolved variable ${env.FLUXION_E2E_NO_SUCH_ROLE}' <<<"$out"; then
  ok "naming the variable"
else
  fail "got: $out"
fi
rm -f "$checkout/by-role.yaml"
