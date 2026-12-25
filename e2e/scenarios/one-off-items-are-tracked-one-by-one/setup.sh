cat >"$HOME/e2e-local.sh" <<'SCRIPT'
#!/bin/bash
echo local-v1 >> "$HOME/local.log"
SCRIPT
path_absent "$HOME/first.log"
