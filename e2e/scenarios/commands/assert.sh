dir_exists "$HOME/e2e-work/nested"
# The shell command ran in workingDir, through a shell (the $(...) expanded).
file_content "$HOME/e2e-work/marker.txt" $'shell:e2e-work\n'
# A pipeline is a shell string, not an argv.
file_content "$HOME/e2e-work/pipeline.txt" $'a\nb\n'
# `sudo` as argv[0] escalates through `sudo -n`.
dir_exists /opt/e2e-root-only
file_owner /opt/e2e-root-only root:root
file_mode /opt/e2e-root-only 750
