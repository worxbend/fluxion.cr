config="$E2E_SCENARIO_DIR/install.conf.yaml"
calls=/tmp/e2e-dotbot-on-path.log
cache="$HOME/.cache/fluxion/tools"

# --- 1. PATH wins --------------------------------------------------------------
# The copy on PATH did the work, with the flags the real dotbot-go takes, and
# the run said it was not the pinned release.
dir_exists "$HOME/e2e-resolution/made-by-dotbot"
file_contains "$calls" "^--config-file $config --dry-run$"
file_contains "$calls" "^--config-file $config$"
output_contains apply "using /usr/local/bin/dotbot from PATH instead of the pinned dotbot v0\.4\.2"
# Nothing was downloaded: not by the dry run, not by the apply.
path_absent "$HOME/.cache/fluxion"

tools() { fluxion tools list --format json | jq -r ".tools[] | select(.tool == \"$1\") | .source"; }
equals "tools list: dotbot comes from PATH" "$(tools dotbot)" "path"
out="$(fluxion tools install dotbot 2>&1)"
equals "tools install leaves a PATH copy alone" "$out" "✔ dotbot is already on PATH at /usr/local/bin/dotbot"
path_absent "$HOME/.cache/fluxion"

# --- 2. no copy anywhere: GitHub unreachable ---------------------------------
sudo rm /usr/local/bin/dotbot
rm -r "$HOME/e2e-resolution"
equals "tools list: dotbot would be downloaded" "$(tools dotbot)" "download"

# Every github.com connection is refused from here until the entry is removed.
echo "127.0.0.1 github.com" | sudo tee -a /etc/hosts >/dev/null
restore_network() { sudo sed -i '/^127\.0\.0\.1 github\.com$/d' /etc/hosts 2>/dev/null || { grep -v '^127\.0\.0\.1 github\.com$' /etc/hosts >/tmp/hosts.e2e; sudo cp /tmp/hosts.e2e /etc/hosts; }; }

set +e
out="$(fluxion apply -c "$E2E_PROFILE" 2>&1)"
code=$?
set -e
equals "apply fails when the tool cannot be fetched" "$code" "5"
grep -q "failed to prepare dotbot: Could not fetch https://github.com/worxbend/dotbot-go/releases/download/v0.4.2/dotbot-linux-amd64.tar.gz" <<<"$out" ||
  fail "the failure does not say what could not be fetched: $out"
grep -q "run \`fluxion tools install dotbot\`, or put a dotbot you installed yourself on PATH" <<<"$out" ||
  fail "the failure does not say what to do about it: $out"
path_absent "$HOME/e2e-resolution"
path_absent "$cache/dotbot"

# A dry run still answers, and says why it has no plan to show.
set +e
out="$(fluxion dry-run -c "$E2E_PROFILE" 2>&1)"
code=$?
set -e
equals "dry-run still exits 0 offline" "$code" "0"
grep -q "no preview from dotbot: Could not fetch" <<<"$out" || fail "dry-run does not explain the missing preview: $out"
grep -q "dotbot --config-file $config --dry-run" <<<"$out" || fail "dry-run lost the command line: $out"

# status cannot know, and says so rather than guessing "missing".
status="$(fluxion status -c "$E2E_PROFILE" --format json 2>/dev/null | jq -r '.items[0] | "\(.status): \(.detail)"')"
[[ "$status" == "unknown: could not ask dotbot: Could not fetch"* ]] ||
  fail "status offline: $status"

set +e
out="$(fluxion tools install dotbot 2>&1)"
code=$?
set -e
equals "tools install fails offline" "$code" "5"
grep -q "Could not fetch" <<<"$out" || fail "tools install offline says nothing useful: $out"

restore_network

# --- 3. download, verified against the pinned digests, then the cache ----------
# All three, from the live release assets: this is what proves the digests in
# KnownTools still describe what GitHub serves.
for tool in dotbot nerd-fonts-installer binstaller; do
  cmd_ok "tools install $tool" fluxion tools install "$tool"
  equals "tools list: $tool comes from the cache" "$(tools "$tool")" "cache"
done
equals "the cached dotbot is dotbot-go 0.4.2" "$("$cache/dotbot/v0.4.2/dotbot" --version)" "Dotbot-Go version 0.4.2"
cmd_ok "the cached installer is v1.0.7" bash -c "'$cache/nerd-fonts-installer/v1.0.7/nerd-fonts-installer' --version | grep -q '^nerd-fonts-installer v1\.0\.7 '"
cmd_ok "the cached binstaller runs" "$cache/binstaller/v0.5.0/binstaller" --version
equals "cached tools are private to the user" "$(stat -c %a "$cache/dotbot/v0.4.2/dotbot")" "700"

# Cached means no network: with GitHub unreachable again, everything works.
echo "127.0.0.1 github.com" | sudo tee -a /etc/hosts >/dev/null
out="$(fluxion tools install dotbot 2>&1)" || fail "tools install of a cached tool went to the network: $out"
equals "tools install reports the cached copy" "$out" "✔ dotbot v0.4.2 is already cached at $cache/dotbot/v0.4.2/dotbot"
out="$(fluxion apply -c "$E2E_PROFILE" 2>&1)" || fail "apply from the cache failed offline: $out"
dir_exists "$HOME/e2e-resolution/made-by-dotbot"
restore_network
