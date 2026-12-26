file_content /etc/sudoers.d/90-e2e-no-lecture $'Defaults:tester !lecture\n'
file_mode /etc/sudoers.d/90-e2e-no-lecture 440
file_owner /etc/sudoers.d/90-e2e-no-lecture root:root

if [[ "$E2E_STAGE" == final ]]; then
  # One syntax error in any sudoers file and sudo refuses to run at all —
  # for the user who would fix it too. visudo is asked first.
  fluxion_run broken apply -c "$E2E_SCENARIO_DIR/broken.yaml"
  exit_is broken 5
  output_contains broken 'visudo rejects its content'
  path_absent /etc/sudoers.d/91-e2e-typo
  cmd_ok "sudo still works" as_root true
  equals "nothing was left beside it" "$(as_root find /etc/sudoers.d -name '91-e2e-typo*' | wc -l)" "0"
fi
