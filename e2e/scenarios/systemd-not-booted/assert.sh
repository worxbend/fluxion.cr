symlink_to /etc/systemd/system/multi-user.target.wants/e2e-offline.service /etc/systemd/system/e2e-offline.service
symlink_to "$HOME/.config/systemd/user/default.target.wants/e2e-offline-user.service" "$HOME/.config/systemd/user/e2e-offline-user.service"
output_lacks apply 'has not been booted'
output_lacks apply 'Failed to connect'
# A skipped setting is not a failed phase: what depends on it still runs.
file_content "$HOME/.e2e-after-systemd" reached
