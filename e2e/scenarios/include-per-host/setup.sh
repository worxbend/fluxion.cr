checkout="$HOME/dotfiles/fluxion"
mkdir -p "$checkout/hosts" "$checkout/distros" "$HOME/.config/fluxion"
cp profile.yaml "$checkout/workstation.yaml"
ln -s "$checkout/workstation.yaml" "$HOME/.config/fluxion/default.yaml"

overlay() { # NAME MARKER [OWNER]
  local vars=""
  [[ -n "${3:-}" ]] && vars="vars: {owner: \"$3\"}"
  cat <<YAML
apiVersion: fluxion.dev/v1alpha1
kind: ProfileOverlay
metadata:
  name: $1
spec:
  $vars
  steps:
    - name: $1
      commands:
        probeCommand: test -f "\$HOME/included/$2"
        commands:
          - test -f "\$HOME/included/$2" || touch "\$HOME/included/$2"
YAML
}

overlay common common >"$checkout/common.yaml"
overlay this-host this-host "$(cat /proc/sys/kernel/hostname)" >"$checkout/hosts/$(cat /proc/sys/kernel/hostname).yaml"
overlay other-host other-host somebody-else >"$checkout/hosts/fluxion-e2e-other-machine.yaml"
overlay this-distro this-distro >"$checkout/distros/$(grep -oP '^ID=\K.*' /etc/os-release).yaml"
overlay other-distro other-distro >"$checkout/distros/fedora.yaml"
