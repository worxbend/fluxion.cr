# complete.bash LINE... — prints what bash would offer for the words given,
# the last one being the word under the cursor.
source <(fluxion completion bash)
COMP_WORDS=(fluxion "$@")
COMP_CWORD=$#
_fluxion
printf '%s\n' "${COMPREPLY[@]}"
