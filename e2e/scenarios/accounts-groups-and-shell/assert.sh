groups_of() { id -nG "$1" | tr ' ' '\n' | sort | tr '\n' ' '; }

check() {
  equals "tester's groups" "$(groups_of tester)" "e2e-created e2e-docker e2e-libvirt tester wheel "
  equals "the other user's groups" "$(groups_of e2e-other)" "e2e-docker e2e-other "
  equals "tester's login shell" "$(getent passwd tester | cut -d: -f7)" "/usr/bin/sh"
  equals "root's login shell is untouched" "$(getent passwd root | cut -d: -f7)" "/usr/bin/bash"
}
check

[[ "$E2E_STAGE" == final ]] || exit 0

status_of() {
  fluxion status -c "$E2E_PROFILE" --format json |
    jq -r --arg key "$1" '.items[] | select(.key == $key) | "\(.status): \(.detail)"'
}

sudo gpasswd -d tester e2e-libvirt >/dev/null
sudo gpasswd -d e2e-other e2e-docker >/dev/null
sudo chsh -s /bin/bash tester >/dev/null 2>&1

equals "a lost membership is reported" "$(status_of e2e-libvirt)" "missing: not installed"
equals "the other user's lost membership is reported" "$(status_of e2e-other:e2e-docker)" "missing: not installed"
equals "a kept membership is not" "$(status_of e2e-docker)" "installed: installed (probe)"
equals "a changed shell is reported" "$(status_of /usr/bin/sh)" "missing: drifted: is /bin/bash, want /usr/bin/sh"

cmd_ok "apply heals the drift" fluxion apply -c "$E2E_PROFILE"
check
equals "status is clean again" \
  "$(fluxion status -c "$E2E_PROFILE" --format json | jq '.summary.missing + .summary.unknown')" "0"

# /bin is /usr/bin on Arch, so the same shell under its other name is not drift.
sudo chsh -s /bin/sh tester >/dev/null 2>&1
equals "the same shell by another path is not drift" "$(status_of /usr/bin/sh)" "installed: installed (probe: /bin/sh)"
sudo chsh -s /usr/bin/sh tester >/dev/null 2>&1
