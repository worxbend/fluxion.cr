# refused DESCRIPTION REGEX FLUXION-ARGS... — validate exits 3 and says why.
refused() {
  local description=$1 pattern=$2 out code
  shift 2
  out="$(fluxion validate "$@" 2>&1)" && code=0 || code=$?
  equals "$description: exit code" "$code" "3"
  if grep -Eq -- "$pattern" <<<"$out"; then ok "$description: says so"; else fail "$description: expected /$pattern/, got: $out"; fi
}

refused "two profiles in one file" \
  "2 WorkstationProfile documents: 'one' \(two-profiles\.yaml#1\), 'two' \(two-profiles\.yaml#2\); a plan is built from exactly one" \
  -c two-profiles.yaml
refused "two profiles from two -c" \
  "3 WorkstationProfile documents: 'e2e-base' \(base\.yaml\), 'one' \(two-profiles\.yaml#1\), 'two'" \
  -c base.yaml -c two-profiles.yaml
refused "an overlay with no profile" \
  "no WorkstationProfile among the documents given, only ProfileOverlay 'lonely' \(overlay-only\.yaml\)" \
  -c overlay-only.yaml
refused "two overlays of one name" \
  "ProfileOverlay 'same' is declared 2 times: duplicate-overlays/a\.yaml, duplicate-overlays/b\.yaml; overlay names are unique" \
  -c base.yaml -c duplicate-overlays
refused "another tool's file in the directory" \
  "stray-kind/tool\.yaml: unsupported kind 'BinaryDistributionProfile'; expected WorkstationProfile or ProfileOverlay" \
  -c base.yaml -c stray-kind
refused "a required include that is not there" \
  "spec\.include\[0\]: file does not exist: .*/include-missing/hosts/nobody\.yaml" \
  -c include-missing/base.yaml
refused "an include that is a second profile" \
  "base\.yaml: is included by include-missing/includes-a-profile\.yaml and must be a ProfileOverlay, but its kind is 'WorkstationProfile'" \
  -c include-missing/includes-a-profile.yaml
# Reaching one file twice is not a duplicate: it is read once.
cmd_ok "a file named twice is read once" fluxion validate -c base.yaml -c overlay-only.yaml -c overlay-only.yaml

# Nothing ambiguous was half-applied: a refusal comes before any plan.
out="$(fluxion plan -c two-profiles.yaml 2>&1)" && code=0 || code=$?
equals "plan refuses the same way" "$code" "3"
