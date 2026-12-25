# A machine with no AUR helper and none of the packages.
cmd_fails "paru is not installed" command -v paru
pkg_absent shellcheck-bin tty-clock-git
