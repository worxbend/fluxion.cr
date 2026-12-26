# End-to-end scenarios

The specs under `spec/` drive every executor through a `FakeShellRunner`, so
they prove the argv Fluxion builds and nothing about what that argv does. The
scenarios here close that gap: each one applies a real profile, with the real
binary, as an ordinary user with `sudo`, against a real pacman — inside a
throwaway CachyOS (or Arch) container.

```bash
./dev e2e                       # every scenario, 4 at a time
./dev e2e -j 8                  # more at once
./dev e2e pacman-packages       # one, by directory name
./dev e2e --os arch             # archlinux:latest instead of cachyos/cachyos
./dev e2e cachyos-workstation-apply   # a HEAVY scenario runs only when named
./dev e2e --keep file-writes    # leave a failed scenario's container up
./dev e2e-shell file-writes     # a shell in a fresh container for it
./dev e2e-shell --systemd       # ... with systemd as PID 1
```

`fluxion apply` never runs on the host. The harness only ever starts
containers, and labels everything it creates `fluxion-e2e=1`.

## What a scenario is

A directory under `e2e/scenarios/`, named for what it proves:

| File | | |
|---|---|---|
| `profile.yaml` | required¹ | The `WorkstationProfile` to apply. |
| `assert.sh` | optional | Post-conditions. Runs after the first apply and again at the end. |
| `setup.sh` | optional | Arranges the container before anything else runs. |
| `scenario.conf` | optional | Settings — see below. Variable assignments only. |
| `transcript` | optional | Commands and what each must do — see [Transcripts](#transcripts). |
| anything else | optional | Scripts or files the profile refers to by relative path. |

¹ unless `scenario.conf` sets `PROFILE`, or the scenario is a `transcript` alone.

A tree that more than one scenario needs lives under `e2e/fixtures/` and is
copied into place by each `setup.sh`. `fixtures/system-bootstrap/` is the
checkout `examples/cachyos-workstation` reads its dotfiles, binstaller profile
and font list from: the dotbot configs and the binstaller profile are the real
ones, the font list is cut to three families, and the files the dotbot configs
link are stand-ins — apart from `.zshrc` and `.tmux.conf`, which the
assertions start a shell and install plugins from. The one change to a real
file is in `.files/arch/install.conf.yaml`: its three `for …; do; …` loops are
zsh syntax, which dotbot's `/bin/sh` rejects (`tools-dotfiles-shell-failure`
pins that), so the fixture has them as `for …; do …`.

The scenario runs as user `tester` (uid 1000, passwordless `sudo` unless
`scenario.conf` says `SUDO=password`) in a container of its own. The repository is mounted read-only at `/repo`, so the
scenario directory is `/repo/e2e/scenarios/<name>` and Fluxion runs with that
as its working directory.

## What the runner does with it

In order, each step producing named **checks**. A failed check does not stop
the run — the later stages still execute, so one run reports everything.

| Stage | Command | Checks |
|---|---|---|
| *setup* | `setup.sh` | `setup:exit` |
| `validate` | `fluxion validate -c P` | `validate:exit`, `validate:output` |
| `dry-run` | `fluxion dry-run -c P`, snapshot before and after | `dry-run:exit`, `dry-run:output`, `dry-run:{packages,pacman,tree,sums,state}-unchanged` |
| `apply` | `fluxion apply -c P $APPLY_ARGS` | `apply:exit`, `apply:output` |
| `assert` | `assert.sh` with `E2E_STAGE=apply` | `assert:apply` |
| `reapply` | the same `fluxion apply` again, snapshot before and after | `reapply:exit`, `reapply:output`, `reapply:nothing-executed`, `reapply:{packages,pacman,tree,sums}-unchanged` |
| `drift` | `fluxion status --format json`, `fluxion diff --format json`, then `assert.sh` with `E2E_STAGE=final` | `status:exit`, `diff:exit`, `drift:status`, `drift:diff`, `assert:final` |
| `transcript` | every command in the `transcript` file | `transcript:NAME:exit`, `transcript:NAME:output`, `transcript:NAME:PART-unchanged` |

A **snapshot** is what "the host" means to the harness:

- `packages` — `pacman -Q`, names and versions.
- `pacman` — every `installed` / `reinstalled` / `upgraded` / `downgraded` /
  `removed` line of `/var/log/pacman.log`. This is what catches a reinstall,
  which leaves `pacman -Q` exactly as it was.
- `tree` — type, mode, owner, size, mtime and link target of everything under
  `/etc`, `/usr/local`, `/opt` and `$HOME` (plus `WATCH`). mtime is in there
  on purpose: a file rewritten with identical bytes is still a write.
- `sums` — sha256 of every regular file under the same paths.
- `state` — Fluxion's state directory, `~/.local/share/fluxion`. Compared
  only around the dry run; a real apply is meant to write it.

The `tree` and `sums` parts leave out Fluxion's own state directory and its
run logs (`~/.local/state/fluxion`): every apply writes a log, which is the
point of one and not a change to the machine.

`reapply` asks the convergence question two ways. The snapshots ask whether
running the same command twice leaves the machine alone. `nothing-executed`
asks whether Fluxion *knows* it is done: the closing `Summary:` line of the
second apply must report `0 changed` — nothing executed at all, not even a
command that happened to change nothing. (There used to be a third stage,
`skip`, running `apply --skip-already-installed`; that is what a plain apply
does now. A `skip` in `STAGES` is ignored.)

`drift:status` requires `missing`, `unknown`, `stateOnly` and `versionDrift`
all to be zero in `status --format json`, and `drift:diff` requires `changes`
to be empty.

## Transcripts

The fixed pipeline tests one thing well: applying a profile. A command that
is not part of it — `generate`, `import`, `doctor`, `diff --exit-code`, a
completion script — or a flow of several commands is tested with a
`transcript`: a list of commands, each followed by what it must do.

```text
# Blank lines and lines starting with # are ignored.

@ generate
$ fluxion generate
~ Generated profile: /home/tester/\.config/fluxion/default\.yaml

@ refuses-to-clobber
$ fluxion generate
= 2
~ already exists
!~ Generated profile

@ dry-run
$ fluxion dry-run
% unchanged packages pacman state
```

| Line | |
|---|---|
| `@ NAME` | Names the next command. Its checks are `transcript:NAME:exit`, `transcript:NAME:output` and `transcript:NAME:PART-unchanged`. Without one the command is `step-N`. |
| `$ COMMAND` | A bash command line, run from `$HOME/work` (created empty, writable) with stdin closed. `$S` is the scenario directory. Pipes, `&&` and `$(…)` work; the exit code is bash's. |
| `= N` | The exit code it must return. Default 0. |
| `~ REGEX` | Some line of its output (stdout and stderr together) must match. Extended regex. |
| `!~ REGEX` | No line of its output may match. |
| `% unchanged PARTS` | The snapshot parts — any of `packages pacman tree sums state` — that must be identical before and after it. |

Commands run in order in one container, so a later one sees what an earlier
one did. Each one's output is kept in `t-NAME.out`.

A scenario with a `transcript` and no `profile.yaml` runs the transcript and
nothing else. With both, the transcript runs after the pipeline; `STAGES`
chooses otherwise, e.g. `STAGES="validate apply transcript"`. `KNOWN_BUGS`
takes transcript check ids like any other.

## `scenario.conf`

Bash, sourced on the host and in the container, so it must contain nothing
but variable assignments. `$REPO` (`/repo`) and `$HOME` (`/home/tester`) are
available. Everything is optional:

| Variable | Default | |
|---|---|---|
| `MODE` | `plain` | `systemd` boots the container with systemd as PID 1, for `systemd-unit`, `system-setting`, `timedatectl`, `systemctl --user`. |
| `SUDO` | `nopasswd` | `password` gives `tester` a workstation's sudo: any command, after typing a password. See [Password sudo and terminals](#password-sudo-and-terminals). |
| `APPLY_TTY` | `0` | `1` runs the `apply` and `reapply` stages on a terminal of their own and types the password when sudo asks for it there. Add `--no-tui` to `APPLY_ARGS`, or the selector will wait for a key. |
| `PROFILE` | `profile.yaml` | Relative to the scenario, or absolute: `PROFILE="$REPO/examples/workstation-arch.yaml"`. May be a directory, which Fluxion reads as one composed profile. |
| `STAGES` | see below | Space-separated subset of `validate dry-run apply assert reapply drift transcript`. |
| `APPLY_ARGS` | empty | Extra arguments for every `apply`, e.g. `--yes` or `--phase base`. |
| `TIMEOUT` | `900` | Seconds for the whole scenario. |
| `HEAVY` | `0` | `1` for a scenario that downloads gigabytes. A plain `./dev e2e` leaves it out; it runs when named (`./dev e2e example-arch-apply`) or with `FLUXION_E2E_HEAVY=1`. `cachyos-workstation-apply` is the largest: a whole workstation, tens of minutes and some 20 GB of disk while it runs. |
| `EXPECT_VALIDATE_EXIT` | `0` | |
| `EXPECT_DRYRUN_EXIT` | `0` | |
| `EXPECT_APPLY_EXIT` | `0` | |
| `EXPECT_REAPPLY_EXIT` | same as apply | |
| `EXPECT_<STAGE>_OUTPUT` | empty | `VALIDATE`, `DRYRUN`, `APPLY`, `REAPPLY`. One extended regex per line; each must match some line of that stage's output. |
| `EXPECT_REAPPLY_EXECUTED` | `0` | Items the second apply may still execute — one per item that runs every time by design: an `assert`, a `system-update`. (`EXPECT_SKIP_EXECUTED` is read as an alias.) |
| `EXPECT_STATUS_UNKNOWN` | `0` | Items `status` may call unknown — a probe that exists and cannot answer. An item with no probe is reported from state and is not one of them. |
| `EXPECT_STATUS_MISSING`, `_STATE_ONLY`, `_VERSION_DRIFT` | `0` | |
| `WATCH=(…)` | empty | Extra paths to snapshot. |
| `SNAPSHOT_EXCLUDE=(…)` | empty | Paths to leave out of `tree` and `sums`. |
| `KNOWN_BUGS=(…)` | empty | See below. |

Default `STAGES`: the first six, plus `transcript` when the scenario has
that file, or `transcript` alone when it has no profile. If `EXPECT_VALIDATE_EXIT` is not 0, only
`validate`. If `EXPECT_APPLY_EXIT` is not 0, `validate dry-run apply assert` —
a run that is meant to fail has no converged state to re-apply.

### Expecting failure

A scenario about a failure says which exit code and which words:

```bash
EXPECT_APPLY_EXIT=5
EXPECT_APPLY_OUTPUT='fluxion-e2e-no-such-package .*failed
^Blocked phases: dependent$'
```

and its `assert.sh` checks what the failed run still did and did not do.

### A scenario that exposes a bug in Fluxion

Keep the scenario as it should be, and name the checks that fail because of
the bug:

```bash
KNOWN_BUGS=(
  "reapply:pacman-unchanged|a plain second apply reinstalls every package"
)
```

Each entry is `check-id|what is wrong`. The scenario then reports **XFAIL**
and does not fail the run — but only those checks are excused. Any other
failing check is still a **FAIL**, so a known bug cannot hide a new one. Once
a listed check passes the scenario reports **XPASS**, which *does* fail the
run: fix the bug, delete the entry, in the same change.

Do not weaken a scenario to make it pass. An assertion that is true of the
product goes in; if the product does not meet it, that is what `KNOWN_BUGS`
is for.

## Password sudo and terminals

By default `tester` has `NOPASSWD: ALL` and the runner gives Fluxion no
terminal — an unattended bootstrap. Two switches turn that into the machine
its owner sits at.

`SUDO=password` makes sudo ask: `tester` gets a password
(`$E2E_SUDO_PASSWORD`) and the sudoers of a default Arch or CachyOS install,
`tester ALL=(ALL:ALL) ALL`, with sudo's default per-terminal credential
cache. Change the rest from `setup.sh`:

```bash
echo 'Defaults timestamp_timeout=0.2' | as_root tee /etc/sudoers.d/20-scenario >/dev/null
```

In that mode a bare `sudo` in `setup.sh` or `assert.sh` would stop to ask
too, so the harness and your scripts use `as_root CMD...` for their own root
work. It goes through the one `NOPASSWD` rule left in place (for
`/e2e/lib/as-root`), works in both modes, and never creates a sudo
credential — so it cannot hide a prompt Fluxion owes the user.

`/e2e/lib/pty-run` is the terminal. It runs a command as the leader of a new
session on a fresh pty, copies what the terminal shows to stdout, and types
when the output matches:

```bash
/e2e/lib/pty-run --timeout 120 \
  --on '\[sudo\] password for [^:]*: ' "$E2E_SUDO_PASSWORD\n" \
  -- fluxion apply --no-tui -c "$E2E_PROFILE" >"$E2E_OUT/typed.out" 2>&1
```

`--on REGEX TEXT` types every time new output matches, `--once` the first
time only; `TEXT` takes escapes (`\n`, `\x03` for Ctrl-C). Its exit status is
the command's. Patterns are matched with escape sequences removed, which is
what makes the TUI drivable — but the TUI repaints only the cells that
changed, so match short fragments and allow for missing spaces
(`'enter\s*run'`, `'to\s*leave'`). `APPLY_TTY=1` is this, applied to the
runner's own apply stages; call it yourself from `assert.sh` for anything
else: a wrong password, Ctrl-C at the prompt, the TUI
(`sudo-password-refusals`, `sudo-password-session` and
`stuck-commands-are-stopped` do all three; `ctrl-c-on-a-terminal` types
Ctrl-C at a running command, `password-sudo-whole-workstation` is a whole
bootstrap on one password, `tui-apply-journey` takes an apply through the
TUI from the selector to what is left on the screen after a checkpoint, and
`tui-run-report` does the same for a converged, a failing, a paused, a
resumed, a backed-out and a dry run).

What the TUI drew cannot be read back line by line, but what `apply` prints
once the UI has closed can: strip the escapes and the `\r`s and take
everything from `^Summary:` on, as `tui-apply-journey` and `tui-run-report`
do.

Each `pty-run` is a new terminal, so sudo asks again in each one: "the
password was asked for exactly once" is `grep -c '\[sudo\] password for'`
on one transcript.

## `assert.sh` and `setup.sh`

Bash, run as `tester` under `set -euo pipefail` from the scenario directory,
with these helpers already loaded (`e2e/lib/assert.sh`). Each prints `ok - …`
or `not ok - …` and carries on; the script fails at the end if any did. A
plain command that fails aborts the script at once.

```bash
pkg_installed NAME...            pkg_absent NAME...
file_exists PATH                 dir_exists PATH            path_absent PATH
file_content PATH EXPECTED       # the whole file: file_content /etc/x $'a=1\n'
file_contains PATH REGEX         file_lacks PATH REGEX
file_mode PATH 644               file_owner PATH root:root
symlink_to PATH TARGET
cmd_ok "description" CMD...      cmd_fails "description" CMD...
equals "description" "$actual" "expected"
output_contains STAGE REGEX      output_lacks STAGE REGEX   # apply, reapply, dry-run, validate, status, diff
state_has ITEM_KEY [NAME]        state_lacks ITEM_KEY [NAME]  # Fluxion's state; NAME is a metadata.name, default: any
fluxion_run NAME ARGS...         # an extra fluxion run; output in $E2E_OUT/NAME.out
exit_is NAME CODE                executed_is NAME COUNT     # of a stage or a fluxion_run
unit_enabled UNIT                unit_active UNIT           # MODE=systemd
as_root CMD...                   # root, whatever SUDO mode the scenario is in
ok "message"                     fail "message"
```

Environment: `E2E_STAGE` (`setup`, `apply`, `final`), `E2E_OUT` (the stage
logs: `$E2E_OUT/apply.out` and so on), `E2E_SCENARIO_DIR`, `E2E_PROFILE`,
`E2E_STATE_DIR`, `E2E_SUDO_PASSWORD`. `sudo` works in the default mode;
`as_root` works in both. Use `setup.sh` to assert the starting point as
well as to arrange it — `pkg_absent tree` there is what makes
`pkg_installed tree` later mean something.

## Writing one

1. `mkdir e2e/scenarios/<name>` and write `profile.yaml`. Give
   `metadata.name` a value of its own.
2. Write `assert.sh` with the post-conditions.
3. `./dev e2e <name>` and read `.dev/e2e/latest/<name>/runner.log`.

Things that will otherwise surprise you:

- **Commands without a probe.** A `commands` step with no `probeCommand`
  runs once and is then skipped on the record of that run, and `status`
  reports it as applied. Give it a `probeCommand` when the scenario is about
  the host being asked.
- **Flows the stages do not cover.** Drift, resume after a checkpoint, a
  killed run, a second profile: drive them from `assert.sh` with
  `fluxion_run`, guarded by `[[ "$E2E_STAGE" == apply ]]`, and trim `STAGES`
  when a later stage would be comparing snapshots around a run that is meant
  to do work. `drift-is-reported-and-repaired`, `interrupt-checkpoint-resumes`
  and `kill-9-mid-run-keeps-state` are examples.
- **`${var}` in shell strings.** A shell string (`run`, a string in
  `commands`, `probeCommand`, an inline script) is never substituted into:
  `$HOME` and `${HOME}` are expanded by the shell, and a profile variable
  there is refused. Pass profile values through `env` or `argv`.
- **`${...}` in file content.** `file-writes` content *is* interpolated; write
  `$${HOME}` for a literal `${HOME}` in the written file.
- **Strict parsing.** An unknown key anywhere in the profile fails `validate`
  with exit 3. A scenario that needs a field Fluxion does not have yet cannot
  smuggle it in.
- **Packages.** Pick small ones the image does not already ship (`tree`,
  `bc`, `lsof` are used here), never `sudo`, `jq`, `python`, `diffutils`,
  `findutils`, `grep` or `sed` — the harness itself relies on those being
  present.
- **The network.** Packages come from the real mirrors. Downloads are cached
  across runs, so only the first run of a new package pays for it.

## The AUR and Flatpak in a container

Both work in the plain container, with some limits worth knowing before
writing a scenario for them.

**AUR.** The image has no helper. A profile gets one with an `aur-helper`
step: from the `cachyos` repository on CachyOS, and built from the AUR with
makepkg under `--os arch`, which exercises the other path. Builds run as
`tester`, never as root. Use small packages — `shellcheck-bin` (a repacked
binary) and `tty-clock-git` (cloned and compiled) are in use — and expect a
scenario to take a minute or two. `sudo` is passwordless in those scenarios;
what a helper does when sudo wants a password — it calls `sudo pacman`
itself, and has to find the run's session alive — is
`password-sudo-whole-workstation`.

**Flatpak.** What works without privileges or a system bus:

- `flatpak remote-add`, `install`, `list`, `remotes` and `info` with `--user`;
- the same with `--system` through `sudo`.

What does not:

- A system-scope change *without* sudo. It needs the system bus and polkit,
  and fails with "Unable to connect to system bus". That is the reason Fluxion
  uses sudo for system scope, but the polkit path itself — a prompt on a
  desktop session — cannot be reproduced here.
- Running an application: `flatpak run` needs bubblewrap, which needs user
  namespaces Docker does not grant. Installs print three `bwrap: No
  permissions to create a new namespace` lines for the same reason — the
  post-install triggers do not run — and still succeed. Scenarios assert on
  what is installed, never on running it.
- A real application from Flathub is too big for the default suite: the
  smallest one brings a platform runtime of more than a gigabyte.
  `flatpak-scopes` builds a repository of its own instead (`flatpak
  build-export`, an application and a runtime of a few hundred bytes), which
  goes through the same install, dependency and listing code. Real Flathub is
  used for the remote descriptor and for one tiny runtime extension
  (`org.gtk.Gtk3theme.Adwaita-dark`); `example-arch-apply` and
  `cachyos-workstation-apply` (`HEAVY=1`) install real applications, the
  second with OBS Studio's plugins, which are runtime extensions.
- Neither image's `flatpak` package configures a remote: after
  `pacman -S flatpak`, `flatpak remotes --system` is empty on Arch and on
  CachyOS alike. A profile that installs from Flathub declares it under
  `spec.sources.flatpak`, and a scenario that wants to see a remote *added*
  should still assert in `setup.sh` that it is absent first.

## Where the logs go

`.dev/e2e/<run-id>/<scenario>/`, with `.dev/e2e/latest` pointing at the last
run. Nothing under `.dev/` is tracked.

| File | |
|---|---|
| `result` | The verdict, then one line per failed or excused check. |
| `runner.log` | The whole run, every command and its output, in order. |
| `checks.tsv` | `pass`/`fail`, check id, message. |
| `<stage>.out`, `<stage>.exit` | Fluxion's output and exit code for that stage. |
| `t-<name>.out` | The output of one transcript command. |
| `assert.sh.<stage>.out`, `setup.sh.setup.out` | The hooks' output. |
| `snap/<name>/` | Each snapshot; `snap/A..B.<part>.diff` for every one that differed. |
| `state/` | Fluxion's state directory as the scenario left it. |
| `pacman.log`, `container.log`, `journal.log` | From the container. |

## How it stays fast and parallel-safe

- **One container per scenario**, no fixed names, removed afterwards. A run
  is identified by a label, and only that run's containers are cleaned up.
- **Two image layers.** The base — the distro, fully upgraded, with `sudo`
  and the test user — is tagged by a hash of `e2e/image/` and the ISO week,
  shared by every worktree, and built under a host-wide lock. The second
  layer holds one worktree's binary and runner scripts and is tagged with
  that worktree's id. Containers are started from the image *id*, so
  rebuilding while a run is in flight changes nothing for it.
- **The package cache** is a volume (`fluxion-e2e-pkgcache-<os>`) mounted in
  every container as pacman's *second* `CacheDir`. pacman reads packages from
  it and downloads only into the container's own first `CacheDir`, so no two
  containers write the same file. When a scenario ends the runner copies what
  was downloaded into the volume, each file under a unique name and then
  renamed into place.
- **The toolchain** mounts the source read-only and keeps the shards and the
  compiler cache in a volume per worktree; the shards git cache is shared
  and installs into it take a lock.

The base image goes stale as the mirrors move on: its sync database starts
naming package versions the mirrors no longer carry. It is rebuilt every ISO
week by itself; `./dev e2e-image --refresh` forces it.
