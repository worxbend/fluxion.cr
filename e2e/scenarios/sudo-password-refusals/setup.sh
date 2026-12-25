pkg_absent tree lsof
path_absent /etc/e2e-sudo-refusals.conf
cmd_fails "sudo wants a password" sudo -n true
