out="$(fluxion validate -c second-document.yaml 2>&1)" && code=0 || code=$?
equals "a file with two profiles is refused" "$code" "3"
if grep -q "2 WorkstationProfile documents: 'e2e-two-documents' (second-document.yaml#1), 'e2e-never-read' (second-document.yaml#2)" <<<"$out"; then
  ok "the refusal names both profiles and where each is"
else
  fail "expected the two-profile message, got: $out"
fi
