equals "timezone is set" "$(timedatectl show -p Timezone --value)" "Europe/Warsaw"
symlink_to /etc/localtime ../usr/share/zoneinfo/Europe/Warsaw
unit_enabled e2e-demo.service
unit_active e2e-demo.service
