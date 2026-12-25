user_conf="$HOME/.config/e2e-drift/app.conf"

file_content "$user_conf" $'colour=blue\n'
file_content /etc/e2e-drift/app.conf $'level=info\n'
file_content /etc/e2e-drift/secret.key $'token=s3cr3t\n'
file_mode /etc/e2e-drift/secret.key 600
file_owner /etc/e2e-drift/secret.key root:root
file_content /etc/e2e-drift/motd $'welcome to the e2e host\n'
file_content /etc/e2e-drift/group.conf $'shared=yes\n'
file_owner /etc/e2e-drift/group.conf root:wheel
file_mode /etc/e2e-drift/group.conf 640

# An omitted mode or owner means "leave what is there", not "reset to 0644".
file_content "$HOME/.e2e-drift-private" $'private=yes\n'
file_mode "$HOME/.e2e-drift-private" 600
file_content /etc/e2e-drift-keeps.conf $'keeps=yes\n'
file_mode /etc/e2e-drift-keeps.conf 640
file_owner /etc/e2e-drift-keeps.conf root:wheel

# backup: true keeps the file that was replaced, as private as it was.
file_content /etc/e2e-drift-backup.conf $'generation=new\n'
file_content /etc/e2e-drift-backup.conf.fluxion-bak $'generation=old\n'
file_mode /etc/e2e-drift-backup.conf.fluxion-bak 600

# Nothing staged is left behind, in the destination directories or in /tmp.
equals "no staging files left in /etc/e2e-drift" "$(sudo find /etc/e2e-drift /etc -maxdepth 1 -name '*.fluxion-*' ! -name '*.fluxion-bak' | wc -l)" "0"
equals "no temporary files left in /tmp" "$(find /tmp -maxdepth 1 -name 'fluxion-write*' 2>/dev/null | wc -l)" "0"

[[ "$E2E_STAGE" == final ]] || exit 0

# --- drift: each kind of it is visible to status and diff, and apply heals it

status_of() {
  fluxion status -c "$E2E_PROFILE" --format json |
    jq -r --arg key "$1" '.items[] | select(.key == $key) | .status'
}

detail_of() {
  fluxion status -c "$E2E_PROFILE" --format json |
    jq -r --arg key "$1" '.items[] | select(.key == $key) | .detail'
}

before_untouched="$(sudo stat -c '%y %i' /etc/e2e-drift/motd)"

printf 'colour=red\n' > "$user_conf"                       # content, user file
sudo chmod 0666 /etc/e2e-drift/app.conf                    # mode
printf 'token=leaked\n' | sudo tee /etc/e2e-drift/secret.key >/dev/null  # content, unreadable file
sudo chown tester /etc/e2e-drift/group.conf                # owner
sudo rm /etc/e2e-drift-keeps.conf                          # gone

equals "edited user file is reported" "$(status_of "$user_conf")" "missing"
equals "status says why" "$(detail_of "$user_conf")" "drifted: content differs"
equals "chmod-ed file is reported" "$(status_of /etc/e2e-drift/app.conf)" "missing"
equals "status names the mode" "$(detail_of /etc/e2e-drift/app.conf)" "drifted: mode is 0666, want 0644"
equals "edited root-only file is reported" "$(status_of /etc/e2e-drift/secret.key)" "missing"
equals "chown-ed file is reported" "$(status_of /etc/e2e-drift/group.conf)" "missing"
equals "status names the owner" "$(detail_of /etc/e2e-drift/group.conf)" "drifted: owner is tester, want root"
equals "deleted file is reported" "$(status_of /etc/e2e-drift-keeps.conf)" "missing"
equals "untouched file is still fine" "$(status_of /etc/e2e-drift/motd)" "installed"
equals "diff lists the five drifted files" \
  "$(fluxion diff -c "$E2E_PROFILE" --format json | jq '.changes | length')" "5"

metadata_only="$(sudo stat -c '%Y %i' /etc/e2e-drift/app.conf)"

cmd_ok "apply heals the drift" fluxion apply -c "$E2E_PROFILE"

file_content "$user_conf" $'colour=blue\n'
file_mode /etc/e2e-drift/app.conf 644
file_content /etc/e2e-drift/secret.key $'token=s3cr3t\n'
file_mode /etc/e2e-drift/secret.key 600
file_owner /etc/e2e-drift/group.conf root:wheel
file_mode /etc/e2e-drift/group.conf 640
file_content /etc/e2e-drift-keeps.conf $'keeps=yes\n'
file_mode /etc/e2e-drift-keeps.conf 644
file_owner /etc/e2e-drift-keeps.conf root:root

equals "a file that had not drifted was not rewritten" \
  "$(sudo stat -c '%y %i' /etc/e2e-drift/motd)" "$before_untouched"
equals "a mode-only fix does not rewrite the file" \
  "$(sudo stat -c '%Y %i' /etc/e2e-drift/app.conf)" "$metadata_only"
equals "the backup still holds the original, not a healed copy" \
  "$(sudo cat /etc/e2e-drift-backup.conf.fluxion-bak)" "generation=old"
equals "status is clean again" \
  "$(fluxion status -c "$E2E_PROFILE" --format json | jq '.summary.missing + .summary.unknown')" "0"
