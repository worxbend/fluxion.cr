v300=1ff32085b2b30956fbab58b1520d84d95f18d48d
base="$HOME/e2e-repos"

file_content "$base/not-a-repo/notes.txt" $'precious\n'
path_absent "$base/not-a-repo/.git"

equals "the dirty checkout was not moved" "$(git -C "$base/dirty" rev-parse HEAD)" "$v300"
file_contains "$base/dirty/tpm" '^# my local hack$'

equals "the foreign clone keeps its origin" "$(git -C "$base/other-origin" remote get-url origin)" "https://example.com/someone/else.git"
equals "the foreign clone keeps its commit" "$(git -C "$base/other-origin" log --format=%s -1)" "mine"

# The failed clone left neither a destination nor a staging directory.
path_absent "$base/bad-ref"
equals "no staging directory is left" "$(find "$base" -maxdepth 1 -name '*.fluxion-*' | wc -l)" "0"
