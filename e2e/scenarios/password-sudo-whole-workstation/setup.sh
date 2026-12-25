pkg_absent tree shellcheck-bin
cmd_fails "sudo wants a password" sudo -n true
# Twelve seconds, against sudo's default of five minutes.
echo 'Defaults timestamp_timeout=0.2' | as_root tee /etc/sudoers.d/20-scenario >/dev/null
as_root chmod 0440 /etc/sudoers.d/20-scenario
as_root visudo --check --quiet
