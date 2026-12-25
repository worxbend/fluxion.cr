equals "the login shell was not changed" "$(getent passwd tester | cut -d: -f7)" "/bin/bash"
