#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$HOME/e2e-symlinked"
echo "ran from $(cd "$(dirname "$0")" && pwd)" > "$HOME/e2e-symlinked/marker"
