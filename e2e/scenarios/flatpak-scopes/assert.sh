cmd_ok "the remote was added system-wide" \
  grep -qx e2e-flathub <(flatpak remotes --system --columns=name)
equals "and not for the user" "$(flatpak remotes --user --columns=name)" "e2e-local"

equals "the user has the application" \
  "$(flatpak list --user --app --columns=application)" "org.fluxion.e2e.Hello"
equals "the user has only the runtime branch it needs" \
  "$(flatpak list --user --runtime --columns=application,branch | tr -s '[:space:]' ' ')" "org.fluxion.e2e.Platform 1 "

equals "the system has the application too" \
  "$(flatpak list --system --app --columns=application)" "org.fluxion.e2e.Hello"
equals "the system has both runtime branches" \
  "$(flatpak list --system --runtime --columns=branch | sort | tr '\n' ' ')" "1 2 "

state_has e2e-flathub
state_has org.fluxion.e2e.Hello
state_has org.fluxion.e2e.Platform//2
