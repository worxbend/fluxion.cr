out="$HOME/e2e-interp"

# spec.vars beats the environment; built-ins resolve; $${...} is literal.
file_content "$out/values" "profile-shell
hello from e2e-interpolation
tester
$(grep -oP '^ID=\K.*' /etc/os-release)
/repo/e2e/scenarios/interpolation-escapes-and-shell
\${HOME} stays literal
"

# The shell expanded its own syntax; Fluxion touched none of it.
file_content "$out/shell" "/home/tester fallback default
"
file_content "$out/script" "2 beta report e2e-interp
"
# shellcheck disable=SC2016
file_content "$out/escape" '$${x}
'

# The literal ${...} is the whole point: it must reach the file unexpanded.
# shellcheck disable=SC2016
file_content "$out/zshenv" 'export PATH="${HOME}/.local/bin:${PATH}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
# written for tester
'

# A relative source resolves against the profile's directory.
file_content "$out/motd" "shipped beside the profile
"
