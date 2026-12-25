file_mode /etc/e2e-modes/readable.conf 644
file_mode /etc/e2e-modes/private.conf 600
file_mode /etc/e2e-modes/script.sh 755
file_mode /etc/e2e-modes/quoted.conf 640
file_content /etc/e2e-modes/version $'1.20\n'
output_contains dry-run 'arch 2024\.10'
