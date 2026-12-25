# What an interrupted pacman leaves behind: the lock file, and nobody
# holding it.
sudo touch /var/lib/pacman/db.lck
cmd_fails "no pacman is running" pgrep -x pacman
