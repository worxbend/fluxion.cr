# The container's overlay was merged, the other machines' were not.
file_content "$HOME/where" container
path_absent "$HOME/guest"
output_contains dry-run 'printf container'
output_lacks dry-run 'printf vm'
# site, then common, as spec.include lists them: common is last and wins.
file_content "$HOME/who" $'common\n'
