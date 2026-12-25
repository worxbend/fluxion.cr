#!/usr/bin/env bash
# What a hand-written bootstrap script does: escalate for the one line that
# needs it.
set -euo pipefail
target="${1:-/opt/e2e-workstation-script}"
sudo install -d -m 0755 "$target"
date +%s | sudo tee "$target/ran-at" >/dev/null
