#!/bin/sh
# The hook examples/workstation-ubuntu.yaml runs after its packages are in:
# the place for whatever a package list cannot say. This one only reports
# what it was called for, so the example applies as shipped; replace the
# body with your own. Exit 75 ("try again later") is accepted by the example
# as well as 0.
#
#   ubuntu-post-packages.sh --profile NAME
set -eu

profile=
while [ $# -gt 0 ]; do
  case "$1" in
    --profile)
      [ $# -ge 2 ] || { echo "--profile needs a name" >&2; exit 2; }
      profile=$2
      shift 2
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 2
      ;;
  esac
done
[ -n "$profile" ] || { echo "usage: $0 --profile NAME" >&2; exit 2; }

echo "packages for $profile are installed"
