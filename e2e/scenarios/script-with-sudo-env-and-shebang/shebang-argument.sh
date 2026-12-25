#!/bin/bash -u
# `-u` comes from the shebang: an unset variable is fatal only when it reached
# the interpreter.
case "$-" in
  *u*) echo "nounset=on" > "$HOME/e2e-shebang-argument.txt" ;;
  *) echo "nounset=off" > "$HOME/e2e-shebang-argument.txt" ;;
esac
