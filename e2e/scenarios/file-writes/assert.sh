file_content "$HOME/.e2e-user.conf" $'# written by fluxion\ngreeting=hello from fluxion\n'
file_mode "$HOME/.e2e-user.conf" 600
file_owner "$HOME/.e2e-user.conf" tester:tester

file_content /etc/e2e-system.conf $'enabled=true\n'
file_mode /etc/e2e-system.conf 644
file_owner /etc/e2e-system.conf root:root

file_content /etc/e2e-copied.conf $'copied=yes\n'
file_mode /etc/e2e-copied.conf 640
file_owner /etc/e2e-copied.conf root:root
