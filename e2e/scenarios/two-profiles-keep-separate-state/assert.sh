home="$E2E_SCENARIO_DIR/home.yaml"

if [[ "$E2E_STAGE" == apply ]]; then
  file_content "$HOME/applied.log" $'applied\n'

  fluxion_run home-apply apply -c "$home"
  exit_is home-apply 0
  executed_is home-apply 1
fi

file_content "$HOME/applied.log" $'applied\napplied\n'
file_exists "$E2E_STATE_DIR/e2e-work.state.json"
file_exists "$E2E_STATE_DIR/e2e-home.state.json"
path_absent "$E2E_STATE_DIR/default.state.json"
state_has note e2e-work
state_has note e2e-home

fluxion_run home-status status -c "$home" --format json
equals "the other profile sees nothing left over" \
  "$(jq -c '.summary | [.missing, .unknown, .stateOnly]' "$E2E_OUT/home-status.out")" "[0,0,0]"
