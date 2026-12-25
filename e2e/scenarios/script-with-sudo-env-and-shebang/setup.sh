path_absent /opt/e2e-sudo-script.txt

# sudo writes what it ran to a log that outlives the run; here to a file the
# assertions can read.
echo 'Defaults logfile=/var/log/e2e-sudo.log' | as_root tee /etc/sudoers.d/10-e2e-log >/dev/null
as_root chmod 0440 /etc/sudoers.d/10-e2e-log
