# Files that exist before Fluxion ever runs, with modes and owners of their own.
(umask 077 && printf 'private=no\n' > "$HOME/.e2e-drift-private")
sudo install -m 0640 -o root -g wheel /dev/null /etc/e2e-drift-keeps.conf
printf 'generation=old\n' | sudo tee /etc/e2e-drift-backup.conf >/dev/null
sudo chmod 0600 /etc/e2e-drift-backup.conf
file_mode "$HOME/.e2e-drift-private" 600
