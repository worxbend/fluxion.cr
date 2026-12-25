file_content "$HOME/.config/e2e-app/settings.conf" $'theme=dark\n'
file_owner "$HOME/.config/e2e-app" tester:tester
file_content /etc/e2e-app/conf.d/10-defaults.conf $'level=info\n'
file_owner /etc/e2e-app/conf.d root:root
