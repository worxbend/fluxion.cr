file_content "$HOME/.config/e2e-app/settings.conf" $'theme=dark\n'
file_owner "$HOME/.config/e2e-app" tester:tester
file_owner "$HOME/.config/e2e-app/settings.conf" tester:tester
file_mode "$HOME/.config/e2e-app" 755

file_content /etc/e2e-app/conf.d/10-defaults.conf $'level=info\n'
file_owner /etc/e2e-app root:root
file_owner /etc/e2e-app/conf.d root:root
file_mode /etc/e2e-app 755
file_mode /etc/e2e-app/conf.d 755
file_owner /etc/e2e-app/conf.d/10-defaults.conf root:root

output_contains dry-run 'mkdir.*/etc/e2e-app/conf\.d'
