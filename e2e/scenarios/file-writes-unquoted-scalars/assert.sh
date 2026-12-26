file_mode /etc/e2e-modes/readable.conf 644
file_mode /etc/e2e-modes/private.conf 600
file_mode /etc/e2e-modes/script.sh 755
file_mode /etc/e2e-modes/quoted.conf 640
file_content /etc/e2e-modes/version $'1.20\n'
output_contains dry-run 'arch 2024\.10'
file_content "$HOME/words" $'on\noff\nyes\nno\n+3\n1_000\n'
file_content "$HOME/variables" $'1 no\n'
output_contains dry-run '^  off$'

# The directory does not exist yet, so the preview is two commands — on two
# lines. Joined, `write` read as an argument to `mkdir`.
output_contains dry-run '^ +\$ mkdir -p /etc/e2e-modes$'
output_contains dry-run '^ +\$ write /etc/e2e-modes/readable\.conf content mode 0644$'
