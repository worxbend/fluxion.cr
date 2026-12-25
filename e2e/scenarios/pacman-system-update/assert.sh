pkg_installed tree

# The keyrings first, so packages signed with a key newer than the installed
# keyring still verify; then the upgrade from the databases just fetched.
keyrings="$(grep -n "Running '[^ ]*pacman -Sy --needed --noconfirm archlinux-keyring" /var/log/pacman.log | head -1 | cut -d: -f1)"
upgrade="$(grep -n "Running '[^ ]*pacman -Su --noconfirm'" /var/log/pacman.log | head -1 | cut -d: -f1)"
if [[ -n "$keyrings" && -n "$upgrade" ]] && ((keyrings < upgrade)); then
  ok "keyrings were refreshed before the upgrade"
else
  fail "expected 'pacman -Sy --needed --noconfirm archlinux-keyring…' and then 'pacman -Su --noconfirm' in pacman.log"
fi
if grep -q '^ID=cachyos$' /etc/os-release; then
  file_contains /var/log/pacman.log "Running '[^ ]*pacman -Sy --needed --noconfirm .*cachyos-keyring"
fi
cmd_fails "nothing is left to upgrade" pacman -Qu
