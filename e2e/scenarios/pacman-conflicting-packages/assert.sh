pkg_installed cronie tree bc
pkg_absent fcron
state_lacks fcron
output_contains apply 'fcron-[^ ]+ and cronie-[^ ]+ are in conflict'
