cmd_ok "yay is installed" yay --version
pkg_installed tty-clock-git
cmd_ok "it is a foreign package" pacman -Qqm tty-clock-git
state_has yay
state_has tty-clock-git
