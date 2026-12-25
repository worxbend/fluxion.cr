check() {
  equals "RTC is in UTC" "$(timedatectl show -p LocalRTC --value)" "no"
  equals "NTP is off" "$(timedatectl show -p NTP --value)" "no"
  equals "timezone is set" "$(timedatectl show -p Timezone --value)" "Europe/Warsaw"
  equals "locale is set" "$(localectl status | grep -o 'LANG=.*')" "LANG=en_US.UTF-8"
  file_content /etc/locale.conf $'LANG=en_US.UTF-8\n'
}
check

[[ "$E2E_STAGE" == final ]] || exit 0

status_of() {
  fluxion status -c "$E2E_PROFILE" --format json |
    jq -r --arg key "$1" '.items[] | select(.key == $key) | "\(.status): \(.detail)"'
}

sudo timedatectl set-local-rtc 1 2>/dev/null
sudo timedatectl set-timezone UTC
sudo localectl set-locale LANG=C.UTF-8

equals "RTC drift is reported" "$(status_of localRtc)" "missing: drifted: is yes, want no"
equals "timezone drift is reported" "$(status_of timezone)" "missing: drifted: is UTC, want Europe/Warsaw"
equals "locale drift is reported" "$(status_of locale:LANG)" "missing: drifted: is C.UTF-8, want en_US.UTF-8"
equals "NTP has not drifted" "$(status_of ntp)" "installed: installed (probe: no)"

cmd_ok "apply heals the drift" fluxion apply -c "$E2E_PROFILE"
check
equals "status is clean again" \
  "$(fluxion status -c "$E2E_PROFILE" --format json | jq '.summary.missing + .summary.unknown')" "0"
