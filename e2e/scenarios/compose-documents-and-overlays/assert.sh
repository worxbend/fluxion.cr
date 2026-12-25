file_exists "$HOME/compose/base"
file_exists "$HOME/compose/appended"
file_exists "$HOME/compose/added-step"
file_exists "$HOME/compose/added-phase"
file_content "$HOME/compose/greeting" "from-the-overlay"

# Switched off by the overlay, and the overlay for another machine.
path_absent "$HOME/compose/unwanted"
path_absent "$HOME/compose/elsewhere"
path_absent "$HOME/compose/from-second-config"

plan="$(fluxion plan -c "$E2E_PROFILE" --format json)"
reason() { jq -r --arg n "$1" '.skippedEntries[] | select(.name == $n) | "\(.kind): \(.reason)"' <<<"$plan"; }
equals "steps, in the order the documents contributed them" \
  "$(jq -r '[.phases[].steps[].name] | join(" ")' <<<"$plan")" "marker greeting added-step added-phase"
equals "the patched step runs both commands" \
  "$(jq -r '.phases[0].steps[0].items | length' <<<"$plan")" "2"
equals "the disabled step is listed" "$(reason unwanted)" "commands: disabled (enabled: false)"
case "$(reason elsewhere)" in
  "overlay: when.hostname is "*", needs fluxion-e2e-not-this-machine") ok "the skipped overlay says why" ;;
  *) fail "skipped overlay reason: '$(reason elsewhere)'" ;;
esac
equals "the profile's name is the state key" "$(jq -r .profileName <<<"$plan")" "e2e-compose-documents"

# A second -c is merged after the first, so its var wins and its command is
# appended last.
both="$(fluxion plan -c "$E2E_PROFILE" -c extra/more.yaml --format json)"
equals "a second -c patches the same step" "$(jq -r '.phases[0].steps[0].items | length' <<<"$both")" "3"
fluxion render -c "$E2E_PROFILE" -c extra/more.yaml >"$HOME/rendered.yaml"
file_contains "$HOME/rendered.yaml" '^ +greeting: from-the-second-config$'
file_contains "$HOME/rendered.yaml" '^# +base/added-step +\(.*profile\.yaml#2\)$'
cmd_ok "the rendered composition is itself a valid profile" fluxion validate -c "$HOME/rendered.yaml"
equals "and plans what the composition plans" \
  "$(fluxion plan -c "$HOME/rendered.yaml" --format json | jq -c .phases)" "$(jq -c .phases <<<"$both")"
