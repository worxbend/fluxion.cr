# Start from the opposite of the profile wherever the container allows it.
# (NTP cannot be switched on in a container, and Docker bind-mounts
# /etc/hostname, so `ntp: true` and `hostname` are not exercised here.)
sudo timedatectl set-local-rtc 1 2>/dev/null
equals "RTC starts in local time" "$(timedatectl show -p LocalRTC --value)" "yes"
equals "the container starts in UTC" "$(timedatectl show -p Timezone --value)" "UTC"
equals "the locale starts as C.UTF-8" "$(localectl status | grep -o 'LANG=.*')" "LANG=C.UTF-8"
