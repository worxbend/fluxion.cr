pkg_absent tree bc
# Never named by the profile, so never touched.
pkg_installed lsof

if [[ "$E2E_STAGE" == apply ]]; then
  equals "exactly one package was removed" "$(grep -c '\[ALPM\] removed ' /var/log/pacman.log)" "1"
  cmd_ok "and it was tree" grep -q '\[ALPM\] removed tree ' /var/log/pacman.log
fi

# The plan words a removal as a removal.
plan="$(fluxion plan -c "$E2E_PROFILE" --format json)"
equals "the step is a removal" "$(jq -r '.phases[0].steps[0].type' <<<"$plan")" "package-removal"
equals "its items say so" "$(jq -r '[.phases[0].steps[0].items[].displayName] | join(", ")' <<<"$plan")" "remove tree, remove bc"
equals "and are typed apart from installs" "$(jq -r '.phases[0].steps[0].items[0].type' <<<"$plan")" "package_removal"

# Installing and removing one package in one profile can never converge.
out="$(fluxion validate -c contradiction.yaml 2>&1)" && code=0 || code=$?
equals "a package both installed and removed is refused" "$code" "3"
if grep -q "step 'debloat' removes tree, which step 'tools' installs" <<<"$out"; then
  ok "naming both steps"
else
  fail "expected the contradiction message, got: $out"
fi

# Only the managers with an exact installed-probe take the field.
out="$(fluxion validate -c unsupported.yaml 2>&1)" && code=0 || code=$?
equals "state on a kind without removal is refused" "$code" "3"
if grep -q "spec.steps\[0\].spec.state: unknown field 'state'" <<<"$out"; then ok "as an unknown field"; else fail "got: $out"; fi

if [[ "$E2E_STAGE" == final ]]; then
  # Put back by hand, the package is drift: the declared state no longer holds.
  sudo pacman -S --noconfirm tree >/dev/null
  equals "status sees the reinstalled package as missing its declared state" \
    "$(fluxion status -c "$E2E_PROFILE" --format json | jq -r '.summary.missing // .missing')" "1"
  equals "and words it as a removal that has not happened" \
    "$(fluxion status -c "$E2E_PROFILE" --format json | jq -r '.items[] | select(.key == "tree") | .detail')" "still installed"
  # And in words a person reads: the one destructive thing Fluxion does was
  # listed under "Would install", as a package that is "missing".
  fluxion diff -c "$E2E_PROFILE" >"$E2E_OUT/diff-text.out" 2>&1 || true
  if grep -A1 '^Would remove:$' "$E2E_OUT/diff-text.out" | grep -q 'remove tree (package_removal): still installed'; then
    ok "diff lists the pending removal under Would remove"
  else
    fail "diff does not word the removal as one: $(cat "$E2E_OUT/diff-text.out")"
  fi
  cmd_fails "and never under an install heading" grep -Eq 'Would (install|apply)' "$E2E_OUT/diff-text.out"
  fluxion status -c "$E2E_PROFILE" >"$E2E_OUT/status-text.out" 2>&1 || true
  cmd_ok "status says the package is to remove" grep -Eq 'remove tree +to remove +still installed' "$E2E_OUT/status-text.out"
  cmd_ok "and that the one already gone is absent" grep -Eq 'remove bc +absent' "$E2E_OUT/status-text.out"

  fluxion apply -c "$E2E_PROFILE" >/dev/null
  pkg_absent tree
fi
