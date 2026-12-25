equals "the key has the one declared value" "$(git -C / config --global --get-all credential.helper)" "store"
equals "the stale second value is gone" "$(git -C / config --global --get-all user.email)" "e2e@example.invalid"
equals "an empty value is set" "$(git -C / config --global --get-all core.pager; echo "exit=$?")" $'\nexit=0'
