# attempt NAME COMMAND... — runs it, keeping the output and the exit code.
attempt() {
  local name=$1 code=0
  shift
  "$@" >"$E2E_OUT/$name.out" 2>&1 </dev/null || code=$?
  echo "$code" >"$E2E_OUT/$name.exit"
  sed 's/^/    /' "$E2E_OUT/$name.out"
}

untouched() {
  path_absent /root/.e2e-as-root.conf
  path_absent "$HOME/.e2e-as-root.conf"
  path_absent /opt/e2e-as-root
  path_absent /root/.local/share/fluxion
}

# A root shell with no trace of sudo in its environment, as after `su -`, on
# a console, or in a container build.
root_login=(as_root env -u SUDO_USER -u SUDO_UID -u SUDO_GID -u SUDO_COMMAND -u SUDO_HOME
  HOME=/root USER=root LOGNAME=root NO_COLOR=1)

# --- sudo fluxion apply ---------------------------------------------------------

attempt through-sudo sudo -n fluxion apply --no-tui -c "$E2E_PROFILE"
equals "sudo fluxion apply: exit code" "$(cat "$E2E_OUT/through-sudo.exit")" "2"
file_contains "$E2E_OUT/through-sudo.out" "Refusing to apply through sudo: that would set up root's account, not tester's"
untouched

# --allow-root does not make it a good idea: HOME is root's and the invoking
# user is someone else, and no single account is "the target".
attempt through-sudo-allowed sudo -n fluxion apply --no-tui --allow-root -c "$E2E_PROFILE"
equals "sudo fluxion apply --allow-root: exit code" "$(cat "$E2E_OUT/through-sudo-allowed.exit")" "2"
untouched

# --- a root login ---------------------------------------------------------------

attempt as-root "${root_login[@]}" fluxion apply --no-tui -c "$E2E_PROFILE"
equals "root, unasked: exit code" "$(cat "$E2E_OUT/as-root.exit")" "2"
file_contains "$E2E_OUT/as-root.out" 'Refusing to apply as root: .*pass --allow-root'
untouched

# Previews are not refused: they change nothing.
attempt as-root-dry-run "${root_login[@]}" fluxion dry-run -c "$E2E_PROFILE"
equals "root, dry-run: exit code" "$(cat "$E2E_OUT/as-root-dry-run.exit")" "0"
untouched

# With root struck from sudoers, to show that as root nothing goes through
# sudo: a container image or a fresh install need not have it set up at all.
as_root sed -i '/^root[[:space:]]\+ALL=/d' /etc/sudoers
as_root visudo --check --quiet
attempt root-sudo "${root_login[@]}" sudo -n true
equals "root can no longer use sudo here" "$(cat "$E2E_OUT/root-sudo.exit")" "1"

attempt as-root-allowed "${root_login[@]}" fluxion apply --no-tui --allow-root -c "$E2E_PROFILE"
equals "root --allow-root: exit code" "$(cat "$E2E_OUT/as-root-allowed.exit")" "0"
file_content /root/.e2e-as-root.conf $'home=/root\n'
file_owner /root/.e2e-as-root.conf root:root
dir_exists /opt/e2e-as-root
path_absent "$HOME/.e2e-as-root.conf"
# Root's run kept root's state, and left the user's alone.
dir_exists /root/.local/share/fluxion
path_absent "$E2E_STATE_DIR"
