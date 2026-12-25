pkg_absent lsof

# A mirror that takes the connection and then says nothing, for as long as
# the container lives.
cat >"$HOME/dead-mirror.py" <<'PY'
import socket

listener = socket.socket()
listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
listener.bind(("127.0.0.1", 8099))
listener.listen(64)
held = []
while True:
    held.append(listener.accept()[0])
PY
setsid python3 "$HOME/dead-mirror.py" >/dev/null 2>&1 </dev/null &

as_root cp /etc/pacman.conf /etc/pacman.conf.live
as_root cp /etc/pacman.d/mirrorlist /etc/pacman.d/mirrorlist.live
as_root cp /etc/pacman.d/cachyos-mirrorlist /etc/pacman.d/cachyos-mirrorlist.live 2>/dev/null || true
for list in /etc/pacman.d/mirrorlist /etc/pacman.d/cachyos-mirrorlist; do
  as_root test -f "$list" || continue
  # shellcheck disable=SC2016  # $repo and $arch are pacman's to expand
  echo 'Server = http://127.0.0.1:8099/$repo/os/$arch' | as_root tee "$list" >/dev/null
done
# The harness's shared package cache would hand pacman the file and spare it
# the download this scenario needs it stuck in. pacman's own ten-second
# stall detection would end the download by itself, too.
as_root sed -i -e '/fluxion-e2e\/pkg/d' -e 's/^\[options\]$/[options]\nDisableDownloadTimeout/' /etc/pacman.conf

for _ in $(seq 1 50); do
  (exec 3<>/dev/tcp/127.0.0.1/8099) 2>/dev/null && break
  sleep 0.1
done
