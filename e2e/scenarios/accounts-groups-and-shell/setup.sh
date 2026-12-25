# The harness runs as `tester` through `docker exec --user`, which — like a
# systemd service or a cron job — sets neither USER nor LOGNAME. The account
# has to come from the uid.
equals "USER is not set" "${USER-unset}" "unset"
equals "LOGNAME is not set" "${LOGNAME-unset}" "unset"

sudo groupadd e2e-docker
sudo groupadd e2e-libvirt
sudo useradd --no-create-home e2e-other
cmd_fails "e2e-created does not exist yet" getent group e2e-created
equals "tester starts with bash" "$(getent passwd tester | cut -d: -f7)" "/bin/bash"
