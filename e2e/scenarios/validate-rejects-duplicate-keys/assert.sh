out="$(fluxion validate -c second-document.yaml 2>&1)" && code=0 || code=$?
equals "a file with two documents is refused" "$code" "3"
if grep -q "contains 2 YAML documents; a profile is exactly one" <<<"$out"; then
  ok "the refusal says how many documents it found"
else
  fail "expected the two-document message, got: $out"
fi
