pkg_installed flatpak
equals "flathub is a user remote" "$(flatpak remotes --user --columns=name)" "flathub"
equals "no system remote was added" "$(flatpak remotes --system --columns=name)" ""
cmd_ok "the theme is installed for the user" flatpak info --user org.gtk.Gtk3theme.Adwaita-dark
cmd_fails "nothing was installed system-wide" flatpak info --system org.gtk.Gtk3theme.Adwaita-dark
state_has flathub
state_has org.gtk.Gtk3theme.Adwaita-dark
