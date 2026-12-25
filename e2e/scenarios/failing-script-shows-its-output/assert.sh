# Without --show-output, the reason each command failed is on the screen...
output_contains apply 'e2e-error: libfoo\.so\.3 not found'
output_contains apply 'e2e-fatal: linker failed'
# ...next to the lines that led up to it...
output_contains apply 'e2e-progress line 400'
# ...and not buried under everything the command printed before that.
output_lacks apply 'e2e-progress line 1$'
output_lacks apply 'e2e-compile unit 17$'
output_contains apply '… 381 earlier lines are in the run log'

# `#!/bin/bash -e` was honoured.
output_contains apply 'e2e-errexit: before the failing command'
path_absent "$HOME/e2e-ran-past-the-failure.txt"
