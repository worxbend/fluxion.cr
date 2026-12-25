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
