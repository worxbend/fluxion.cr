# The source setup is not a prelude any more: a phase that has nothing to do
# with flatpak ran before the remote was even attempted.
file_exists "$HOME/before-flatpak"
path_absent "$HOME/.local/share/flatpak"
output_lacks apply 'Failed to start process'
state_lacks org.gtk.Gtk3theme.Adwaita-dark
