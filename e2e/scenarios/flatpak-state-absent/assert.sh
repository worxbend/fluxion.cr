equals "the system no longer has the application" \
  "$(flatpak list --system --app --columns=application)" ""
equals "the user's copy was never named, and stays" \
  "$(flatpak list --user --app --columns=application)" "org.fluxion.e2e.Hello"
# The user-scope removal of a ref only the system has removed nothing.
equals "the system keeps the runtime branch the user-scope step named" \
  "$(flatpak list --system --runtime --columns=branch | sort | tr '\n' ' ')" "1 2 "

if [[ "$E2E_STAGE" == apply ]]; then
  output_contains apply 'org\.fluxion\.e2e\.Platform//2 \.\.\. .*skipped: already absent'
fi
