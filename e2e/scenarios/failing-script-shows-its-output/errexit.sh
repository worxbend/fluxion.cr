#!/bin/bash -e
echo "e2e-errexit: before the failing command"
false
touch "$HOME/e2e-ran-past-the-failure.txt"
