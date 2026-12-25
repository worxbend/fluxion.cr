pkg_absent tree bc lsof
# A real pacman holding the real lock: it sits at "Proceed with
# installation?" until the answer ("n") arrives, half a minute from now.
(sleep 30; echo n) | sudo pacman -S lsof >/dev/null 2>&1 &
disown
for _ in $(seq 1 50); do
  [[ -e /var/lib/pacman/db.lck ]] && break
  sleep 0.1
done
file_exists /var/lib/pacman/db.lck
cmd_ok "a pacman is running" pgrep -x pacman
