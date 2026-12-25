#!/bin/sh
# Stands in for gsettings, which needs a session bus the container has not
# got. Records each call so the scenario can see what the overlay asked for.
mkdir -p "$HOME/.local/state"
echo "$*" >>"$HOME/.local/state/e2e-gsettings.log"
