# complete.zsh 'fluxion st' — prints what zsh's completion system offers for
# the line. Completion only runs inside the line editor, so this drives a
# real interactive zsh on a pseudo-terminal and has `compadd` write down
# every candidate it is handed.
zmodload zsh/zpty
out="$(mktemp)"
zpty shell "zsh -f -i"
zpty -w shell "PS1='' PS2=''; autoload -U compinit; compinit -u -d /tmp/zcompdump-e2e"
zpty -w shell "source <(fluxion completion zsh)"
zpty -w shell "compadd() { local -a hits; builtin compadd -O hits \"\$@\"; print -rl -- \$hits >> $out; builtin compadd \"\$@\" }"
zpty -w shell "bindkey '^I' complete-word"
zpty -w -n shell "$1"$'\t'
# The shell is never asked to exit: it is given time to complete, drained
# without blocking, and then taken down with its terminal.
sleep 2
zpty -r -t shell drained 2>/dev/null
zpty -d shell
sort -u "$out"
