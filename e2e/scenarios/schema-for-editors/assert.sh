schema="$HOME/fluxion.schema.json"
fluxion schema >"$schema"

cmd_ok "the schema is valid JSON" jq -e . "$schema"
cmd_ok "the committed schema is the one this binary prints" \
  cmp "$schema" /repo/schema/fluxion.v1alpha1.schema.json
cmd_ok "and is a well-formed draft-07 schema" \
  python -c 'import json,sys; from jsonschema import Draft7Validator; Draft7Validator.check_schema(json.load(open(sys.argv[1])))' "$schema"

# Everything Fluxion ships and accepts, the schema accepts.
shopt -s nullglob
count=0
for example in /repo/examples/*.yaml /repo/examples/composed/*.yaml /repo/examples/composed/hosts/*.yaml \
  /repo/examples/cachyos-workstation/*.yaml /repo/examples/cachyos-workstation/parts/*.yaml \
  /repo/examples/cachyos-workstation/hosts/*.yaml \
  /repo/examples/registry/profiles/*.yaml "$E2E_PROFILE"; do
  count=$((count + 1))
  if out="$(python validate.py "$schema" "$example" 2>&1)"; then
    ok "schema accepts ${example#/repo/}"
  else
    fail "schema rejects ${example#/repo/}: $out"
  fi
done
if ((count >= 26)); then ok "checked $count files"; else fail "only $count files found"; fi

# Every scenario profile that Fluxion validates is one the schema must take
# too, which is several hundred more fields than the examples use.
for profile in /repo/e2e/scenarios/*/profile.yaml; do
  fluxion validate -c "$profile" >/dev/null 2>&1 || continue
  out="$(python validate.py "$schema" "$profile" 2>&1)" || fail "schema rejects valid ${profile#/repo/}: $out"
done
ok "every valid scenario profile passes the schema"

# And what Fluxion rejects for a misspelt field, the schema rejects at the
# same four places — which is what puts the red underline in the editor.
out="$(python validate.py "$schema" misspelt.yaml 2>&1)" && code=0 || code=$?
equals "the schema rejects the misspelt profile" "$code" "1"
for where in "spec/phases/0: .*'dependson'" "spec/phases/0/steps/0/spec: .*'pakages'" \
  "spec/phases/0/steps/1: .*'pacman-package'" "spec/phases/0/steps/0/when: .*'distro'"; do
  if grep -Eq -- "$where" <<<"$out"; then ok "schema flags $where"; else fail "schema did not flag $where in: $out"; fi
done

out="$(fluxion validate -c misspelt.yaml 2>&1)" && code=0 || code=$?
equals "fluxion validate rejects it too" "$code" "3"
for field in dependson pakages pacman-package distro; do
  if grep -q -- "$field" <<<"$out"; then ok "validate flags $field"; else fail "validate did not flag $field in: $out"; fi
done
