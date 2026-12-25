#!/usr/bin/env bash
# Run by Fluxion as `env bash <this file>`: the file itself is mode 0644.
printf 'bash=%s args=%s last=%s\n' "${BASH_VERSION:+yes}" "$#" "${!#}" > "$HOME/e2e-env-shebang.txt"
