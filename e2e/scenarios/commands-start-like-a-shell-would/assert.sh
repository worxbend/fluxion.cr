file_content /tmp/e2e-tools/relative.txt $'ran from /tmp/e2e-tools\n'
file_content /tmp/e2e-tools/on-path.txt $'found on the item PATH\n'
# SIGPIPE is not ignored, and yes died of it: 128 + 13.
file_content /tmp/e2e-tools/signals.txt $'sigpipe=default yes=141\n'
