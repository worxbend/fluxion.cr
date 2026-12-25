# The apply did source it: the variable reached the command. And the file
# was sourced with no arguments of its own — it used to find its own path
# in $1.
file_content "$HOME/e2e-env.txt" $'from-file=yes args=0\n'
file_exists /tmp/e2e-sourced

if [[ "$E2E_STAGE" == final ]]; then
  # Nothing is run by a command that only reads the profile.
  for arguments in "validate" "plan --no-probe" "graph" "list" "lint"; do
    as_root rm -f /tmp/e2e-sourced
    # shellcheck disable=SC2086
    fluxion $arguments -c "$E2E_PROFILE" >/dev/null 2>&1 || true
    path_absent /tmp/e2e-sourced
  done

  # A command that probes asks with the environment an apply would have.
  fluxion status -c "$E2E_PROFILE" >/dev/null 2>&1 || true
  file_exists /tmp/e2e-sourced
fi
