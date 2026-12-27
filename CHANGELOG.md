# Changelog

What a user of Fluxion would notice, newest first. Versions follow
[Semantic Versioning](https://semver.org); before 1.0 a minor version may
break things, and the entry says where.

## 0.5.1 — 2026-12-27

Nothing changes in how Fluxion behaves. The code was reorganised for
readability, the README was rewritten with images of a real run, and the
site was redrawn.

## 0.5.0 — 2026-12-26

Everything since 0.4.2.

The short version: `apply` now asks the machine what is already there, a
profile is read strictly, the sudo password is asked for once, and all of it
is applied for real, in Arch and CachyOS containers, by an end-to-end suite
that did not exist in 0.4.2. [`docs/quality.md`](docs/quality.md) says what
that suite proves and what it does not.

### Breaking

**`apply` converges by default.** It probes the host before each item and
skips what is in place, so a second `apply` of an unchanged profile executes
nothing and one after a package was removed by hand installs it again. In
0.4.2 a plain `apply` ran everything every time.

- `--skip-already-installed` is accepted and does nothing: it is the default.
- `--force` is new and is the old behaviour: run every item, ask nothing.
- `--re-probe` now means "ignore state", so an item with no probe runs again.
- A command or script with nothing to ask the host about runs once and is then
  skipped on the record of that run, until its own input changes. Give the
  step a `probeCommand`, or the item a `creates` or `unless`, to have the
  machine asked instead.
- `system-update` and `assert` run on every apply and are never recorded.

**Profiles are parsed strictly.** `validate` exits 3 on anything it would
previously have ignored:

- an unknown key at any level, with a did-you-mean;
- a value of the wrong shape, and a duplicate key;
- `args` beside `argv` or `run`, two spellings of the command on one item, and
  item fields written beside `scripts:` instead of on a script;
- an unquoted `~` or `null` among a command's words.

Scalars are read as written. `on`, `off`, `yes` and `no` are booleans only in
fields that are flags; elsewhere they are the words, so `argv: [git, config,
core.autocrlf, off]` passes `off`. `0644`, `1.20` and `+3` are kept as text.
A consequence: `confirm: "yes"` is the flag, quoted or not, so a prompt cannot
consist of `yes`, `no`, `on` or `off` alone.

**State is one file per profile**, `~/.local/share/fluxion/<metadata.name>.state.json`.
0.4.2 kept every profile in `default.state.json`. That file is not migrated:
the first `apply` of each profile probes everything as usual and runs its
un-probeable commands once more. `--profile=default` still points at the old
file, which has the same schema, but its records sit beside a digest of the
whole step where this release records one per item, so the commands of a step
with several of them run once more anyway. Starting from an old state file is
not tested. `spec.policy.statePath` is accepted with a warning and ignored.

**Exit codes.**

| Code | Now |
|---:|---|
| 2 | Also: `--phase` or `--from-phase` naming no phase, in every command that takes them, and an `apply` without `--yes` of a profile whose pending items declare `confirm` — refused before anything runs, where 0.4.2 ran the rest and exited 5 at the item. |
| 5 | Also: a second `apply` of the same profile while one is running, and `state forget` / `state reset` during a run. |
| 10 | New. `diff --exit-code` or `status --exit-code` found a difference; `pin` found a pin out of date (was 1). |
| 75 | Only for a run in which nothing failed. A checkpoint reached after a failure exits 5, and is not used up: the next clean run stops there with 75. |
| 77 | New. A step needs root and sudo would not grant it; nothing was changed. |

**Phases run in the order they are written** wherever `dependsOn` allows.
0.4.2 sorted them by dependency depth, so a closing phase with no `dependsOn`
ran first.

**Other changes a wrapper script could trip over.**

- `apply` refuses a profile whose steps belong to another distribution's
  package manager; guard them with `when`, or pass `--allow-foreign-steps`.
- `snapshot` without `--output` prints to stdout instead of failing.
- `generate`, `import` and `registry` write `apiVersion: fluxion.dev/v1alpha1`.
  `initkit.io/v1alpha1` is still read.
- A checkpoint's instructions are printed one per line, and the closing line
  of every run is `Summary: N changed · N unchanged · N skipped · N failed`.
- The `virtualization` fact can be unknown where it used to say `none`, and
  `gpu` where it used to say `none`: a `when` on either then matches nothing.

### Added

- **An end-to-end harness**, `./dev`, that needs only Docker. `./dev e2e`
  runs 124 scenarios (two more, which download gigabytes, run when named)
  with the real binary, as an ordinary user with sudo, each in a fresh CachyOS
  or Arch container. The usual one goes: validate, dry-run with proof that
  nothing changed, apply, assertions, a second apply with proof that nothing
  ran and nothing changed, then `status` and `diff` with no drift.
- **`examples/cachyos-workstation/`**, a complete workstation — about a
  hundred packages, seven toolchain installers, Flatpak applications, fonts,
  dotfiles, tmux — as one composed profile with a README. The suite dry-runs
  it on every run and applies all of it in a systemd container on request.
- **One sudo password, up front.** `apply` works out whether the selected
  steps need root before it changes anything, lets sudo ask once, and keeps
  the session alive for the run — through pacman, an AUR helper, Flatpak and
  the delegated tools' own `sudo`. Without a terminal it stops with exit 77.
  See [`docs/privileges.md`](docs/privileges.md).
- **Composition.** `-c` takes a directory or several files; `ProfileOverlay`
  documents add packages, switch steps off or change variables on the hosts
  their `when` selects; `spec.include` lists parts in order, with
  `${host.hostname}` in a path for a per-machine file. `fluxion render` prints
  what it all comes to.
- **A compact way to write a profile**: `spec.steps` without phases, a kind as
  a key (`- pacman-packages: [git, curl]`), unnamed steps.
- **Hardware facts for `when`**: `hostname`, `chassis`, `gpu`,
  `virtualization`, beside the distribution. `fluxion facts` prints them.
- **`state: absent`** for `pacman-packages`, `aur-packages` and
  `flatpak-packages`.
- **`aur-helper`**, a kind that installs paru or yay — from a repository where
  one carries it, built from the AUR otherwise.
- **`creates` and `unless`** on a command or script are its probe: `status`,
  `diff`, `plan` and `dry-run` ask them too.
- **New commands**: `facts`, `render`, `schema` (a JSON Schema for editors,
  also committed under `schema/`), `pin` (compute and refresh installer
  digests; `--upgrade` moves `git-repo` and Oh My Zsh pins to upstream's
  head) and `completion` (bash, zsh, fish).
- **Line numbers.** Every diagnostic says which line and column of which file
  it is about, through shorthand, overlays and multi-document files.
- **A run log** for every apply under `~/.local/state/fluxion/runs/`; its path
  closes the summary of a failed run. A failed item is followed by its command
  and the last lines it printed, with no flag needed.
- **`Resume with:`** after a checkpoint, a logout or Ctrl-C: the command that
  carries on, with the flags that decide what runs.
- **One `apply` of a profile at a time.** A second is refused with the first
  one's pid.
- **`--allow-root`**, for a root login that means root. `apply` as root is
  still refused without it.

### Changed

- `status`, `diff`, `plan` and `dry-run` decide the way `apply` does, so a
  preview of a converged machine lists nothing, and an item whose declared
  content changed is reported as pending. `diff` words removals and failing
  checks as such.
- State records each item under a digest of its own input — the command or
  argv, a script's body or file bytes, its arguments, environment, `sudo`,
  shell and working directory — so editing one command of a step runs that
  command again and not the ones beside it. A secret's value is not hashed.
- A dry run asks binstaller, dotbot and nerd-fonts-installer for their own
  plans, and carries on past a `prompt-logout` phase to show the rest.
- Package lists install with `--needed` in one transaction, and one package at
  a time when that fails. A declared package that is installed only as a
  dependency is marked explicit (`pacman -D --asexplicit`) so that removing
  its dependent later does not take it away.
- A sourced `exports.source` file, `~/.local/bin` and what an installer just
  put on `PATH` reach the later steps of the same run, so rustup followed by
  cargo packages works in one apply.
- The terminal UI offers only the phases `--phase` and `--from-phase` left in,
  counts in the words of the closing summary, and leaves on the ordinary
  screen what it took with it: a checkpoint's message, a logout request, the
  failures and the log path.
- `lint` no longer says a command without a probe reruns every time.
- `generate --preset desktop` installs flatpak and declares Flathub, so the
  starter applies on a fresh Arch. `import` writes an `aur-helper` step before
  the AUR packages that need one, and keeps Flatpak scopes.

### Fixed

Grouped by what a user would have seen. Each has an e2e scenario or a unit
spec, named in [`docs/quality.md`](docs/quality.md).

- **pacman.** A failed `-Syu` no longer leaves later installs running against
  refreshed databases (a partial upgrade); keyrings are refreshed first on
  every upgrade path; stale sync databases are recovered from; a stale
  `db.lck` fails fast and a live one is waited for; groups, `repo/name` and
  provided names are probed correctly; `state: absent` of a provided name or
  a group no longer fails with "target not found".
- **`pacman-repository`.** `pacman.conf` is edited atomically with a backup,
  keys are imported and locally signed, an unsigned remote repository is
  refused, and a section with no sync database is synchronised.
- **AUR and Flatpak.** Both converge on a fresh Arch host; builds run under
  `C.UTF-8`; Flatpak removal honours the step's scope; a Flathub remote is
  added only when a step needs it.
- **Files, units, accounts.** `file-writes` compares content, mode and
  owner and writes only what differs; a sudoers drop-in is parsed by `visudo` before it is
  installed; a root-only file that is already right no longer costs a
  password on every apply; `systemd-unit` can disable and unmask and says
  when systemd is not PID 1; `user-groups` and `default-shell` act on the
  real account and refuse a shell that is not in `/etc/shells`.
- **Commands and scripts.** A command starts from its own `workingDir` and
  `PATH`; `SIGPIPE` is at its default, so `yes | head -n1` no longer fails
  under `pipefail`; a timeout kills the whole process tree and quotes the end
  of the output; a command that stops to read the terminal is ended within
  seconds, and one somebody suspended on purpose is left alone; a secret in
  the `env` of a `sudo` item no longer appears on sudo's command line or in
  its log.
- **Installers and tools.** An installer larger than 1 MiB (Miniforge) can be
  pinned and run; several versions of one SDKMAN candidate in a step all
  install; a moved `tool-packages` version pin reinstalls; `git-repo`
  converges to its pin; `git-config` handles a key with several values;
  loading a profile no longer sources the user's shell files.
- **Orchestration.** A checkpoint honours its `when` and is not used up by a
  run in which something failed; a `prompt-logout` phase with failed items is
  not recorded as complete; Ctrl-C stops at a safe boundary with state saved,
  and a second one waits for that stop when nothing is running; state is on
  disk as each item finishes, so `kill -9` loses nothing that completed.
- **CLI.** `--help` after a subcommand describes that subcommand; `state`
  subcommands take `--profile`; a state-only entry says how to resolve it;
  executor notices (lock waits, the `pacman.conf` rewrite, a stale-database
  recovery) are shown without `--show-output`; a dry run prints each command
  of an item on its own line.
- **Facts.** A peripheral's battery no longer makes a desktop a laptop;
  `virtualization` reads the CPU's hypervisor flag before DMI strings;
  `when: {hostname: host.domain}` matches the short name.
- **Examples.** The scripts the Arch and Ubuntu examples name are shipped, and
  the binstaller profiles are written in binstaller's own schema.
- **Downloads.** A download answered with HTTP 429, 500, 502, 503 or 504 is
  asked for again, twice, a few seconds apart, before the step fails. One busy
  CDN response used to fail a step that the next `apply` ran without complaint.

### Removed

- `examples/worxbend-workstation.yaml`, replaced by
  `examples/cachyos-workstation/`.

## 0.4.2 and earlier

Not recorded here; see the commit history up to the `v0.4.2` tag.
