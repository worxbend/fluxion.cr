#!/bin/sh
# A `dotbot` the user installed themselves. Records how it was called — under
# /tmp, so a dry run that calls it still leaves the watched tree alone — and
# does what the config asks only when it is not a dry run.
echo "$*" >>/tmp/e2e-dotbot-on-path.log
case " $* " in
  *" --dry-run "*) echo "step  Would create path $HOME/e2e-resolution/made-by-dotbot" ;;
  *) mkdir -p "$HOME/e2e-resolution/made-by-dotbot" ;;
esac
