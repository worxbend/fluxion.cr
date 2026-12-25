#!/bin/sh
# The hook examples/workstation-arch.yaml runs after its packages are in: the
# place for whatever a package list cannot say. This one only leaves a note
# of when it ran, so the example applies as shipped; replace the body with
# your own.
#
#   arch-post-install.sh --config-dir DIR
set -eu

config_dir=
while [ $# -gt 0 ]; do
  case "$1" in
    --config-dir)
      [ $# -ge 2 ] || { echo "--config-dir needs a directory" >&2; exit 2; }
      config_dir=$2
      shift 2
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 2
      ;;
  esac
done
[ -n "$config_dir" ] || { echo "usage: $0 --config-dir DIR" >&2; exit 2; }

mkdir -p "$config_dir"
date -u +'packages installed %Y-%m-%dT%H:%M:%SZ' > "$config_dir/post-install.stamp"
echo "wrote $config_dir/post-install.stamp"
