file_exists "$HOME/e2e-symlinked/marker"

# With no -c at all, the default location is the symlink.
cmd_ok "validate finds the linked default profile" fluxion validate

out="$(fluxion validate -c "$HOME/.config/fluxion/dangling.yaml" 2>&1)" && code=0 || code=$?
equals "a dangling link is refused" "$code" "3"
if grep -q "is a symbolic link to a file that does not exist" <<<"$out"; then
  ok "and says it is a dangling link"
else
  fail "expected the dangling-link message, got: $out"
fi

out="$(fluxion validate -c "$HOME/.config" 2>&1)" && code=0 || code=$?
equals "a directory is refused" "$code" "3"
