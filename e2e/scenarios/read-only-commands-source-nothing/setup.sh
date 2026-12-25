# A file a profile asks to have sourced. Sourcing runs it — and it sees the
# positional parameters of whoever sources it.
cat >/tmp/e2e-env.sh <<'ENV'
touch /tmp/e2e-sourced
E2E_FROM_FILE=yes
E2E_ARGUMENTS=$#
ENV
