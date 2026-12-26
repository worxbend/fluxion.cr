# A tool that lives outside PATH, the way a cloned bootstrap repository's
# scripts do.
mkdir -p /tmp/e2e-tools
cat >/tmp/e2e-tools/go.sh <<'SCRIPT'
#!/bin/sh
echo "ran from $(pwd)" > /tmp/e2e-tools/relative.txt
SCRIPT
cat >/tmp/e2e-tools/e2e-only-here <<'SCRIPT'
#!/bin/sh
echo "found on the item PATH" > /tmp/e2e-tools/on-path.txt
SCRIPT
chmod +x /tmp/e2e-tools/go.sh /tmp/e2e-tools/e2e-only-here
cmd_fails "the tool is not on the PATH Fluxion starts with" command -v e2e-only-here
