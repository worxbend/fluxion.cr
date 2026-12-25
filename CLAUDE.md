# Fluxion

A Crystal CLI/TUI that bootstraps a Linux workstation from a declarative
`WorkstationProfile` YAML. Primary target: Arch Linux / CachyOS.

## Safety rule

**`fluxion apply` — and anything else that mutates a machine: pacman, sudo,
systemctl — only ever runs inside a container the harness started.** Never on
the host. `./dev e2e` and `./dev fluxion` are the ways to run the binary;
`validate`, `plan`, `dry-run`, `status` and `diff` are read-only but go
through the same containers anyway.

Everything the harness creates in Docker carries the label `fluxion-e2e=1`.
Do not stop, remove or prune any container, image or volume without it.

## Commands

There is no Crystal toolchain on the host. Everything goes through `./dev`,
which runs it in Docker:

```bash
./dev check             # fmt + lint + spec + build; must pass before a commit
./dev fmt [--fix]       # crystal tool format (--check unless --fix)
./dev lint              # ameba src spec
./dev spec [ARGS]       # crystal spec, e.g. ./dev spec spec/executor -e pacman
./dev build             # static binary at .dev/bin/fluxion
./dev e2e [NAME...]     # e2e scenarios in fresh CachyOS containers (-j N, --os arch)
./dev e2e-shell [NAME]  # interactive shell in a scenario container (--systemd)
./dev fluxion ARGS      # run the built binary in a throwaway container, cwd /repo
./dev shellcheck        # the harness's own scripts
./dev all               # check + e2e
./dev clean             # this worktree's volume, images and .dev/
```

`./dev` is safe to run from several git worktrees at once; caches and image
tags are keyed by the worktree path. `./dev clean --all` removes the caches
every worktree shares — do not run it while other work is in flight.

## End-to-end scenarios

`e2e/scenarios/<name>/` holds a `profile.yaml`, an optional `assert.sh`,
`setup.sh` and `scenario.conf`. For each, in a fresh container, the runner
validates, dry-runs and proves nothing changed, applies, runs the assertions,
applies again and proves nothing executed and nothing changed, then checks
`status` and `diff` report no drift. The format is documented in `e2e/README.md`.

```bash
mkdir e2e/scenarios/my-thing        # profile.yaml + assert.sh
./dev e2e my-thing
less .dev/e2e/latest/my-thing/runner.log
```

A command outside that pipeline — `generate`, `import`, `doctor`, a flow of
several — is tested with a `transcript` file in the scenario: commands, each
with the exit code and output it must produce.

The test user has passwordless sudo and Fluxion gets no terminal, unless
`scenario.conf` says `SUDO=password` (sudo asks for `$E2E_SUDO_PASSWORD`) and
`APPLY_TTY=1` (the applies run on a pty and the password is typed).
`/e2e/lib/pty-run` drives anything else that needs a terminal — a wrong
password, Ctrl-C, the TUI — from `assert.sh`. Scripts use `as_root CMD` for
their own root work; it works in both modes. Never `git stash` in a
worktree: the stash is shared by every worktree of the repository.

A scenario that fails because Fluxion is wrong stays as written and lists the
failing checks in `KNOWN_BUGS` (verdict XFAIL). Never weaken an assertion to
get a pass. Fixing the bug means deleting its `KNOWN_BUGS` entry in the same
change — a stale entry turns the scenario XPASS, which fails the run.

## Layout

- `src/fluxion/` — `config/` (YAML to validated steps), `core/` (the data),
  `executor/` (commands, probes, orchestration), `cli/`, `tui/`, `state/`.
- `spec/` — unit specs; they use `Executor::FakeShellRunner` and never spawn a
  package manager.
- `e2e/` — the real-system harness: `image/`, `lib/`, `scenarios/`.
- `examples/` — shipped profiles; `docs/` — reference documentation.

Adding a step kind touches seven places; `docs/development.md` lists them.

## Conventions

- Conventional Commits, one self-contained change each.
- Comments say why, not what.
- A change in behaviour comes with a spec, and with an e2e scenario when it
  changes what happens on a real machine.
