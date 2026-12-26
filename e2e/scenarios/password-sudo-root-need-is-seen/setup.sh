cmd_fails "sudo wants a password" sudo -n true
as_root install -d -m 0750 /etc/e2e-private
