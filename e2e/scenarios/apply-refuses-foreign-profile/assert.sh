# Nothing ran: not even the step that would have worked here.
path_absent "$HOME/e2e-foreign-marker"
output_lacks apply 'guarded-fedora-tools \(dnf\)'

out="$(fluxion doctor -c "$E2E_PROFILE" 2>&1)" || true
if grep -Eq '^\[fail\] target os +fedora 44, but this host is .*: fedora-tools cannot run here' <<<"$out"; then
  ok "doctor reports the mismatch as a failing check"
else
  fail "doctor did not report the target mismatch: $out"
fi
