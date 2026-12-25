id="$(grep -oP '^ID=\K.*' /etc/os-release)"

file_exists "$HOME/when/arch-family"
file_exists "$HOME/when/archlinux-alias"
file_exists "$HOME/when/one-of"
path_absent "$HOME/when/fedora-only"

# The point of the scenario: the derivative's own ID selects it, and only it.
if [[ "$id" == cachyos ]]; then
  file_exists "$HOME/when/cachyos-only"
  expected_host="cachyos (arch)"
else
  path_absent "$HOME/when/cachyos-only"
  expected_host="arch"
fi

# The harness runs every scenario in a container.
file_exists "$HOME/when/in-container"
path_absent "$HOME/when/bare-metal"

file_exists "$HOME/when/env-value"
path_absent "$HOME/when/env-other-value"
path_absent "$HOME/when/env-unset"

# An item-level guard drops the one item, not the step.
file_exists "$HOME/when/item-arch"
path_absent "$HOME/when/item-fedora"

# A skipped entry says why, naming every name the host answers to.
plan="$(fluxion plan -c "$E2E_PROFILE" --format json)"
reason() { jq -r --arg n "$1" '.skippedEntries[] | select(.name == $n) | .reason' <<<"$plan"; }
equals "fedora-only skip reason" "$(reason fedora-only)" "when.distribution is $expected_host, needs fedora"
equals "bare-metal skip reason" "$(reason bare-metal)" "when.virtualization is container, needs none"
equals "env-unset skip reason" "$(reason env-unset)" "when.environment variable FLUXION_E2E_NO_SUCH_VARIABLE is not set"
equals "item skip reason" "$(reason item-for-fedora)" "when.distribution is $expected_host, needs fedora"
equals "phase skip reason" "$(reason fedora-packages)" "phase fedora-phase when.distribution is $expected_host, needs fedora"
