# From /, so no repository's own config is in play.
global() { git -C / config --global --get "$1" || true; }
system() { git -C / config --system --get "$1" || true; }

check() {
  equals "user.name" "$(global user.name)" "E2E Tester"
  equals "user.email" "$(global user.email)" "e2e@example.test"
  equals "pull.rebase" "$(global pull.rebase)" "true"
  equals "init.defaultBranch" "$(global init.defaultBranch)" "main"
  equals "system core.autocrlf" "$(system core.autocrlf)" "input"
  file_owner "$HOME/.gitconfig" tester:tester
  file_owner /etc/gitconfig root:root
}
check

[[ "$E2E_STAGE" == final ]] || exit 0

status_of() {
  fluxion status -c "$E2E_PROFILE" --format json |
    jq -r --arg key "$1" '.items[] | select(.key == $key) | "\(.status): \(.detail)"'
}

git -C / config --global user.email someone@else.test
git -C / config --global --unset pull.rebase
sudo git -C / config --system core.autocrlf true

equals "a changed value is reported" "$(status_of global:user.email)" "missing: drifted: is someone@else.test, want e2e@example.test"
equals "an unset key is reported" "$(status_of global:pull.rebase)" "missing: not installed"
equals "a changed system value is reported" "$(status_of system:core.autocrlf)" "missing: drifted: is true, want input"
equals "an untouched key is not" "$(status_of global:user.name)" "installed: installed (probe: E2E Tester)"

cmd_ok "apply heals the drift" fluxion apply -c "$E2E_PROFILE"
check
equals "status is clean again" \
  "$(fluxion status -c "$E2E_PROFILE" --format json | jq '.summary.missing + .summary.unknown')" "0"
