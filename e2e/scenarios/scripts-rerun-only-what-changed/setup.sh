mkdir -p "$HOME/work-profile"
cp profile.template.yaml "$HOME/work-profile/profile.yaml"
cat >"$HOME/work-profile/local.sh" <<'SCRIPT'
#!/bin/sh
echo "local v1 $*" >> "$HOME/runs-local.txt"
SCRIPT
