# Ran as root, with the profile's variables.
file_content /opt/e2e-sudo-script.txt $'uid=0 greeting=hello from the profile token-length=16\n'
file_owner /opt/e2e-sudo-script.txt root:root
file_content /opt/e2e-sudo-command.txt $'uid=0 mode=shell\n'
file_content /opt/e2e-sudo-argv.txt $'uid=0 mode=argv\n'
# A sensitive value never reaches the terminal, even when the script echoes it.
output_lacks apply 's3cr3t-e2e-value'

# `#!/usr/bin/env bash` on a file without the execute bit.
file_content "$HOME/e2e-env-shebang.txt" $'bash=yes args=2 last=two words\n'
# `#!/bin/bash -u` kept its argument.
file_content "$HOME/e2e-shebang-argument.txt" $'nounset=on\n'

# The secret reached the script (token-length above) without ever being an
# argument: not in the process list while the script ran, and not in sudo's
# log afterwards. The variable that is not a secret is there, as documented.
# The pattern is written so that it does not match itself: these checks run
# through sudo too, and are logged.
file_lacks /opt/e2e-sudo-cmdline.txt 's3cr3t-e2e-valu[e]'
as_root cat /var/log/e2e-sudo.log > /tmp/e2e-sudo-log.txt
file_contains /tmp/e2e-sudo-log.txt 'E2E_GREETING=hello from the profile'
file_lacks /tmp/e2e-sudo-log.txt 's3cr3t-e2e-valu[e]'
