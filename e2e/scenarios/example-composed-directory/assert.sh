id="$(grep -oP '^ID=\K.*' /etc/os-release)"

# From the base profile, written as `pacman-packages: [tree, bc]`.
pkg_installed tree bc

plan="$(fluxion plan -c "$E2E_PROFILE" --format json)"
steps() { jq -r '[.phases[].steps[].name] | join(" ")' <<<"$plan"; }
items() { jq -r --arg s "$1" '[.phases[].steps[] | select(.name == $s) | .items[].key] | join(" ")' <<<"$plan"; }
reason() { jq -r --arg n "$1" '.skippedEntries[] | select(.name == $n) | "\(.kind): \(.reason)"' <<<"$plan"; }

equals "the profile is named by the WorkstationProfile document" "$(jq -r .profileName <<<"$plan")" "composed"
equals "the target is inferred from the host" "$(jq -r .target <<<"$plan")" "arch"

# The overlay for CachyOS patches the base step rather than adding one.
equals "only the base step is planned" "$(steps)" "cli"
if [[ "$id" == cachyos ]]; then
  pkg_installed lsof
  equals "cli has the overlay's package appended" "$(items cli)" "tree bc lsof"
else
  pkg_absent lsof
  equals "cli is as the base wrote it" "$(items cli)" "tree bc"
  equals "the cachyos overlay says why it was left out" "$(reason cachyos)" "overlay: when.distribution is arch, needs cachyos"
fi

# Overlays for other machines add nothing here, and say so.
pkg_absent powertop tlp fwupd
case "$(reason laptop)" in
  "overlay: when.chassis "*) ok "the laptop overlay is listed as skipped: $(reason laptop)" ;;
  *) fail "laptop overlay skip reason: '$(reason laptop)'" ;;
esac
case "$(jq -r '.skippedEntries[] | select(.kind == "include") | .reason' <<<"$plan")" in
  "optional file "*"/hosts/"*".yaml does not exist") ok "the optional host include is listed as skipped" ;;
  *) fail "no skipped include in: $(jq -c .skippedEntries <<<"$plan")" ;;
esac
equals "the step switched off in the base is skipped, not dropped" \
  "$(reason packages-flatpak-packages)" "flatpak-packages: disabled (enabled: false)"

# `render` prints the one document all of that comes to, and it is a profile.
fluxion render -c "$E2E_PROFILE" >"$HOME/rendered.yaml"
cmd_ok "the rendered document validates on its own" fluxion validate -c "$HOME/rendered.yaml"
equals "and plans the same steps and items" \
  "$(fluxion plan -c "$HOME/rendered.yaml" --format json | jq -c .phases)" "$(jq -c .phases <<<"$plan")"
file_contains "$HOME/rendered.yaml" '^# +.*10-base\.yaml +WorkstationProfile composed$'
file_contains "$HOME/rendered.yaml" '^# +.*30-laptop\.yaml +ProfileOverlay laptop — skipped: when\.chassis'
file_contains "$HOME/rendered.yaml" '^ +kind: pacman-packages$'
file_lacks "$HOME/rendered.yaml" '^ +include:'

# The machine the host file is for gets it: the same directory, loaded as
# `thinkpad` would load it.
rm -rf "$HOME/composed"
cp -R /repo/examples/composed "$HOME/composed"
mv "$HOME/composed/hosts/thinkpad.yaml" "$HOME/composed/hosts/$(cat /proc/sys/kernel/hostname).yaml"
host_plan="$(fluxion plan -c "$HOME/composed" --format json)"
equals "the host file adds its step and switches the flatpak step on" \
  "$(jq -r '[.phases[].steps[].name] | join(" ")' <<<"$host_plan")" "cli packages-flatpak-packages firmware"
