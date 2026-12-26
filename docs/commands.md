# Command reference

Fluxion is built around a read-first workflow. The safe commands come first
and the one that changes anything comes last:

```bash
fluxion generate                 # a starter at ~/.config/fluxion/default.yaml
fluxion import all               # ... or a profile of what this machine has
fluxion validate                 # would this run at all?
fluxion lint                     # is it a good profile?
fluxion doctor                   # is this host ready?
fluxion plan                     # what would happen, in order?
fluxion diff                     # what differs from this machine?
fluxion dry-run                  # the real traversal, mutation off
fluxion apply                    # do it
```

## Global options

```text
-c, --config=PATH   Profile file or directory; repeat to add overlays.
                    Without it, see "Which profile" below
    --no-tui        Plain stdout instead of the terminal UI
-v, --verbose       More detail, including backtraces on unexpected errors
    --color         Force colour
    --no-color      Disable colour
-h, --help          Help for a command
-V, --version       Version
```

Global options are accepted on either side of the command:
`fluxion -c work.yaml apply` and `fluxion apply -c work.yaml` are the same.

`--help` answers for whatever precedes it: `fluxion state --help` lists the
subcommands of `state`, and `fluxion state forget --help` prints the options
of `forget`.

`-c` takes a file, which may hold several `---` documents, or a directory,
which stands for every `*.yaml` and `*.yml` file directly inside it in name
order. Given more than once, all of it is read. However many files that is,
it is one profile: exactly one `WorkstationProfile`, with every
`ProfileOverlay` merged into it. [Composition](config-schema.md#composition-several-files-one-profile)
has the rules, and [`render`](#render) shows the result.

```bash
fluxion plan -c ~/dotfiles/fluxion/                    # a directory
fluxion plan -c base.yaml -c work-laptop.yaml          # a base and an overlay
```

Colour is decided from whether stdout is a terminal, honouring `NO_COLOR` and
`FORCE_COLOR`. Output piped into a file or a pager is plain automatically, so
it is safe to parse without passing a flag.

### Which profile

Without `-c`, the profile is the first of these that exists:

1. the file `FLUXION_CONFIG` names — a variable naming a missing file is an
   error, never a reason to fall through to the next candidate;
2. `./fluxion.yaml`, then `./fluxion.yml`, in the current directory — so
   `cd ~/dotfiles && fluxion apply` works with no flag at all;
3. `$XDG_CONFIG_HOME/fluxion/default.yaml`, which is
   `~/.config/fluxion/default.yaml` unless you set the variable.

A profile found this way is named on stderr (`Using profile PATH (…)`), so it
is never a surprise and `--format json` on stdout stays parseable. When none
exists the error lists everywhere that was looked.

## Environment

| Variable | Effect |
|---|---|
| `FLUXION_CONFIG` | The profile to use when `-c` is not given |
| `NO_COLOR` | Set to anything and colour goes away |
| `FORCE_COLOR` | Colour even when the output is a pipe |
| `FLUXION_SPINNER` | Which animation marks work in flight — see [`spinners`](#spinners) |
| `FLUXION_THEME` | Which colour palette the terminal UI draws in — see [the terminal UI](#the-terminal-ui) |
| `FLUXION_ASCII` | Set to anything and the terminal UI draws in plain ASCII |

`FLUXION_SPINNER` is read by both the plain reporter and the terminal UI, so
they always agree. An unrecognised name falls back to the default rather than
failing the run, and so does an unrecognised `FLUXION_THEME` — no run should
ever stop over decoration.

## Exit codes

Scripts branch on these, so they are fixed:

| Code | Meaning |
|---:|---|
| 0 | Success |
| 1 | Unexpected failure (a bug) |
| 2 | Bad arguments, or a selector matching nothing |
| 3 | The profile could not be loaded or did not validate |
| 4 | Local filesystem or stream failure |
| 5 | Something outside Fluxion failed |
| 10 | `diff --exit-code` or `status --exit-code` found a difference, or `pin` found a pin out of date — an answer, not an error |
| 75 | Stopped at an explicit checkpoint — not a failure |
| 77 | A step needs root and sudo would not grant it; nothing was changed — see [privileges](privileges.md) |
| 130 | Stopped at a safe boundary after an interrupt |

75 is only ever reported for a run in which nothing failed. A run that reaches
a checkpoint after a failure exits 5: a wrapper that treats 75 as "log out and
carry on" must not be told that over a broken step. Such a run does not use
the checkpoint up — the next clean run stops there with 75.

5 is also what a second `apply` of a profile gets while the first is still
running; see [`apply` converges](#apply-converges).

---

## `apply`

Makes the host match a profile.

```bash
fluxion apply -c workstation.yaml
fluxion apply --phase base --phase desktop
fluxion apply --from-phase development
fluxion apply --force --phase dotfiles
```

```text
--dry-run                 Show what would happen, change nothing
--phase=NAME              Run only these phases (repeatable, or comma-separated)
--from-phase=NAME         Start from this phase, skipping earlier ones
-y, --yes                 Approve items that declared confirm
--force                   Run every item, without asking the host or state
--re-probe                Ignore saved state: items with no probe run again
--probe-only              Probe and report, change nothing (same as --dry-run)
--skip-already-installed  Deprecated and ignored: this is the default
--show-output             Echo each command's own output
--profile=NAME            State name [default: the profile's metadata.name]
--allow-foreign-steps     Run steps whose package manager this host does not use
--allow-root              Apply to root's own account when run as root
--format=FORMAT           text (default), json, ndjson
```

`--phase` or `--from-phase` naming a phase the profile does not have exits 2
before anything runs.

### `apply` converges

`apply` is safe to run as often as you like. Before it runs an item it asks
the host whether the item is already satisfied, and skips it when it is; a
second `apply` of a machine that already matches the profile executes nothing
and ends with `Summary: 0 changed · N unchanged · 0 skipped · 0 failed`.

| The item | What decides |
|---|---|
| has a probe — packages, files, units, repositories, anything with a `probeCommand` | **The host.** Present means skip, absent means run. What an earlier run recorded does not come into it, so a package removed by hand is installed again. |
| is a command or script with `creates` or `unless` (and no `probeCommand` on its step) | **The host**, through that guard: it is the item's probe. The path exists, or the `unless` command exits 0, and the item is in place — on the first apply of a machine that was set up by hand as much as on the tenth. Otherwise it runs, whatever an earlier run recorded: a `creates` path that is gone again means the command is due again. |
| has no probe — a command or script with no guard, in a step without a `probeCommand` | **State.** It runs once, and is skipped for as long as state records that it succeeded *for the same input*. Its input is its own: the command or argv, an inline body, the bytes of a local `script:` file, a remote script's `sha256`, and its `args`, `env`, `sudo`, `shell` and working directory. Edit any of those and that item runs again — that item only; the other commands of the step are not touched by it, and neither is adding one. |
| has a probe that could not answer — the tool it asks is missing, say | Nothing: it runs. A record of an earlier success is not evidence about a host that cannot be asked, and every kind with a probe is safe to run again. If what the probe needs is what went missing, the item fails and says so. |
| is delegated to a tool with a config of its own — `dotfiles-apply`, `nerd-fonts`, `binstaller-profile` | **The host, and the config.** The tool's own plan is the probe; an edit to the config since the item was last applied makes it run whatever the probe finds. |
| is never finished — `system-update` without a `probeCommand`, `assert` | Nothing: it runs on every apply. |

`--force` skips all of that and runs everything. `--re-probe` asks the host
but ignores state, so the items in the second row run again.
`fluxion state forget --item KEY` makes one of them run again without forcing
the rest.

`dry-run`, `plan`, `status` and `diff` decide the same way, so a preview of a
converged machine lists nothing to do — and after an edit to a delegated
tool's config, or to a command with no probe, all of them say that the item
will run, as `apply` is about to. They run what `apply` would run to find
out, and nothing else: package queries, each `probeCommand`, each `unless`.

A sensitive `env` value (one whose name looks like a secret, or marked so) is
left out of what state records; changing only such a value does not run the
item again. `fluxion state forget --item NAME` does.

Only one `apply` of a profile runs at a time. A second one — another
terminal, a timer, the terminal UI beside a plain run — is refused before it
does anything, with exit 5 and the first one's pid: each run writes the whole
state file from the copy it started with, so two of them would lose each
other's records. `state forget` and `state reset` are refused the same way
while an apply is running. The read-only commands are not: `status`, `diff`,
`plan` and `dry-run` work beside a run. Different profiles do not exclude
each other; they share the package manager, whose lock Fluxion waits for.

### State

What each run did is recorded under
`~/.local/share/fluxion/<metadata.name>.state.json` — one file per profile, so
two profiles applied on one machine never read each other's records.
`--profile=NAME` chooses another name. Names are made safe for a filename:
anything outside letters, digits, `.`, `_` and `-` becomes `-`.

State is written as each item finishes, not at the end of the run, so a run
that is killed — a second Ctrl-C, `kill -9`, a power cut — has lost nothing
that completed, and the next `apply` carries on from there.

If the state file exists and cannot be read (corrupt, written by a newer
Fluxion, writable by another account), `apply` refuses to start and names the
file; a preview carries on without it and says so. If state cannot be
*written*, the run finishes and the summary ends with a `Warning:` line.

Before 0.5 every profile's state was `default.state.json`. That file is not
migrated: the first `apply` of each profile probes everything as usual and runs
its un-probeable commands once more — which is what every plain `apply` did
before.

### What a failure stops

| What failed | What happens |
|---|---|
| An item of a step with `continueOnError: true` (the default for package lists and `commands`) | The rest of the step, the phase and the phases that depend on it carry on. |
| An item of a step with `continueOnError: false` | The step stops there and the phase is **failed**: phases that depend on it, directly or not, are **blocked**. The rest of the failed phase still runs. |
| Anything, in a phase with `execution.continueOnError: false` | The phase ends at that item, failed, and its dependents are blocked. |

In every case the failure is listed, counted in the summary, and the run
exits 5.

### Stopping and carrying on

A run stops before the end at an `interrupt` step, after a `prompt-logout`
phase, or on Ctrl-C. Each time the summary is followed by the command that
carries on:

```text
Resume with: fluxion apply -c /home/me/workstation.yaml
```

It is the same `apply`: what is done is skipped, a checkpoint that has already
stopped a run is passed, and the steps after it — in the same phase and in
later ones — run. A third `apply` has nothing left to do and exits 0.

The command printed is the one that was run, with the config path made
absolute so that it works from any directory: `--phase`, `--from-phase`,
`--profile`, `--yes`, `--re-probe`, `--allow-root`, `--allow-foreign-steps`,
`--show-output` and `--no-tui` are carried over when they were given, so
resuming `apply --phase dotfiles` does not apply the rest of the profile.
`--force` is not: it would run again what is already done.

After the terminal UI, what stopped the run is printed above that line — the
UI showed it and has closed: `Paused at relogin` with the checkpoint's own
message under it, a phase's `Restart required` with its message, or `Stopped
at your request` after Ctrl-C.

### What a run prints

Each item is one line. A success stays one line; a command's own output is
shown only with `--show-output`. A failure is followed, with no flag needed, by
the command that failed and the last twenty lines it printed:

```text
[PHASE] base
  core-tools
    ▸ git ... ✔ ok (3.2s)
    ▸ no-such-package ... ✘ failed (exit 1)
        $ sudo pacman -S --needed --noconfirm no-such-package
        error: target not found: no-such-package
[FAIL] phase base
[BLOCK] desktop waits for base

Summary: 1 changed · 0 unchanged · 0 skipped · 1 failed
Failed items:
  ✘ core-tools/no-such-package (exit 1)
Failed phases: base
Blocked phases: desktop
Log: /home/you/.local/state/fluxion/runs/20261225T122123Z-workstation-55.log
```

The summary always shows the same four counts:

| Count | Means |
|---|---|
| changed | Items this run carried out |
| unchanged | Items left alone because they are already in place: the host has them, or state records a command with no probe as done. See [`apply` converges](#apply-converges). |
| skipped | Entries a `when` excluded on this host, whether that was known when the profile was read or found out when the run reached them |
| failed | Items that failed; the phases they failed and the phases that waited on those are listed below |

A phase with no steps for this host is one line, `[SKIP] name has no steps
for this host`. A dry run shows `would run` in place of `changed`, followed by
what the item would run — one `$` line per command, so an item that creates a
directory and then writes a file shows two.

What Fluxion itself has to say about an item is shown without
`--show-output`, under the item:

- a wait for another process holding the package manager's lock, so it cannot
  be mistaken for a hang, and a lock file that no process holds;
- a batch install that failed and is being retried one package at a time;
- stale pacman sync databases, and the `pacman -Syu` that installs past them;
- a `pacman-repository` step rewriting `pacman.conf` (with where the previous
  version is kept) and the system upgrade that follows it.

### The run log

Every `apply` that may change the host writes a log to
`$XDG_STATE_HOME/fluxion/runs/` (`~/.local/state/fluxion/runs/`), mode 0600:
every phase, step and item, every line a command printed, and every outcome
with its exit code. Its path is printed when the run failed (always with
`-v`), after the terminal UI as well as in plain mode. When the UI closes it
takes the run with it, so what there is to act on is left on the normal
screen: the summary, the failed items with their command and output, what a
checkpoint or a `prompt-logout` phase asked you to do, where a run you
stopped will pick up, the log path — also for a run that stopped part-way
without failing — and the command that resumes. The newest fifty logs are
kept. A dry run writes none.

### Machine-readable runs

`--format json` prints nothing but one document when the run ends; `--format
ndjson` prints one object per event as it happens and closes with a `summary`
event. Both imply `--no-tui`, and work for `dry-run` too.

```bash
fluxion apply --format json | jq '.summary, (.items[] | select(.result == "failed"))'
```

```json
{
  "profileName": "workstation", "configPath": "/home/you/.config/fluxion/default.yaml",
  "mode": "apply", "exitCode": 5, "ok": false,
  "summary": {"changed": 1, "unchanged": 0, "skipped": 0, "failed": 1, "wouldRun": 0, "paused": 0, "blockedPhases": 1},
  "failedPhases": ["base"], "blockedPhases": ["desktop"], "nextPhase": null,
  "logFile": "/home/you/.local/state/fluxion/runs/20261225T122123Z-workstation-55.log",
  "items": [
    {"phase": "base", "step": "core-tools", "key": "git", "result": "changed", "elapsedMs": 3200, "version": null},
    {"phase": "base", "step": "core-tools", "key": "no-such-package", "result": "failed", "exitCode": 1,
     "message": "…", "elapsedMs": 400, "outputTail": ["error: target not found: no-such-package"]}
  ]
}
```

An item's `result` is `changed`, `unchanged`, `skipped`, `failed`, `would-run`
or `paused`; `step` and `key` are the same values `status`, `diff` and `plan`
print for it. A `would-run` item carries `commands`, one list of words per
command it would run, and `command`, the same words in a single list.

A run with a failed item exits 5 even when it also reached a checkpoint: 75
tells a wrapper to carry on after the next login, and it must not do that over
a failed step.

With a real terminal on both ends, `apply` opens the selector first — see
[the terminal UI](#the-terminal-ui). Use `--no-tui` for plain output, which
happens automatically in CI or a pipe.

When a selected step needs root and sudo wants a password, `apply` has sudo
ask for it once, before anything is changed, and keeps that sudo session
alive until the run ends. Where nobody can be asked — no terminal, no
`SUDO_ASKPASS` — it stops with exit 77 instead, having changed nothing.
[privileges.md](privileges.md) has the whole model.

`apply` refuses to run as root, and through `sudo`: there is no safe way to
drop back to your account for the steps that must not be root-owned. A real
root login — a container build, a fresh install — may pass `--allow-root` to
apply the profile to root itself.

Items marked `confirm` need `--yes`. Fluxion does not prompt for them in
either mode — a run that waits for input is a run that hangs unattended.
Without `--yes`, an `apply` that would get to one is refused before it
starts, with exit 2 and the items' names; nothing is changed.

`apply` also refuses a profile written for another distribution: if a step
that is selected on this host installs with a distribution package manager the
host does not have (a `dnf-packages` step on Arch), nothing runs, the steps are
named, and the exit code is 3. Guard those steps with
`when: {distribution: ...}`, or pass `--allow-foreign-steps` to run them
anyway. `dry-run` still previews such a profile.

The first Ctrl-C asks for a clean stop at the next item boundary and prints
how to resume. The second stops the command that is running — interrupted
first, so a package manager releases its lock, and its children with it —
and the run then ends the same clean way. A third exits immediately (a
second that found no command to stop waits for the clean stop instead). Either
way everything that had finished is already in state.

A `--phase` or `--from-phase` naming no phase of the profile exits 2.

## The terminal UI

`apply` and `dry-run` open a full-screen interface when both stdin and stdout
are a terminal. It has two screens, and everything on both is driven from the
keyboard.

### Choosing what to run

The profile is drawn as a fold tree: phases, with their steps underneath.
Everything starts selected, because the common case is running the profile as
written — the selector exists to take things out of that. With `--phase` or
`--from-phase` it offers the phases those leave in the run and no others;
what is then deselected is left out as well.

A run of part of a profile — by flag or by selection — does not clear the
point a stopped run saved to resume from.

- The pane on the right shows what the highlighted row would actually do: a
  step's items, or a phase's steps.
- A phase with only some of its steps selected is marked `[◼]` rather than
  `[✔]`, so the checkbox never claims more than is true.
- If a previous run of this profile finished some phases, the header says so
  and `R` deselects them. A phase only counts as finished while its
  configuration is unchanged, so editing a package list selects it again.
  This is a shortcut that trusts the last run's record: a phase left
  selected is still checked item by item against the machine, and one you
  deselect is not looked at at all.

### Watching it run

The left pane is the same tree, filling in as the run walks it. The right pane
is command output: the live tail of the whole run, or one step's own output
once you pin it with `enter`.

The progress bar is a real fraction, not a sweep — by the time the run starts,
the selector has counted every item it will touch, so the bar can say how much
is behind you and roughly how long is left.

The line at the bottom counts what the closing `Summary:` counts, in the
same words: changed (or would run), unchanged, skipped, failed, paused.

`q` means "stop after the current item" while the run is going and "close this"
once it is over. Pressed again while the run is still stopping, it interrupts
the command that item is running — see
[stopping a privileged command](privileges.md#stopping-a-privileged-command).

When a selected step needs root and sudo wants a password, the prompt comes
between the two screens: the selector gives the terminal back, sudo asks on
the ordinary screen, and the run view opens once it has its answer. The screen is held after the run finishes, so the summary and
every step's output are still there to read.

### Keys

Vim motions, with a space leader and a which-key menu, in the shape an
AstroNvim user already has in their fingers. Press `?` on either screen for the
full list, or `space` and wait to see what can be pressed next.

| Keys | What they do |
|---|---|
| `j` `k`, `↓` `↑` | Next and previous row |
| `gg` `G` | First and last row |
| `gj` `gk` | Next and previous phase |
| `<C-d>` `<C-u>` | Half page down and up |
| `h` `l`, `←` `→` | Close and open a fold; move out of a row that has none |
| `za` `zR` `zM` | Toggle this fold; open every fold; close every fold |
| `tab`, `<C-w>w` | Move between the two panes |
| `?` | The full keybinding list |
| `space` | The which-key menu |
| `<leader>ut` | Next colour palette |
| `q` | Leave, or stop the run; a second `q` stops the running command too |

On the selector:

| Keys | What they do |
|---|---|
| `x`, `<leader><leader>` | Select or deselect this phase or step |
| `a` `n` `i` | Select all, select none, invert |
| `o` | Select only the row under the cursor |
| `R` | Deselect the phases a previous run finished |
| `/` | Find phases, steps and items |
| `enter`, `r` | Start the run |

While it runs:

| Keys | What they do |
|---|---|
| `enter` | Pin this step's output to the right-hand pane |
| `esc` | Back to the live tail of the whole run |
| `f` | Follow the newest output again |
| `e` | Show only what failed |
| `o` | Hide or show the output pane |

Space is the leader, so it cannot also be the checkbox key; `x` toggles a row
without any sequence, and `<leader><leader>` does the same for anyone who
reaches for the menu first.

### Colours

`FLUXION_THEME` picks a palette:

```bash
FLUXION_THEME=tokyo-night fluxion apply
```

`ember` (the default), `tokyo-night`, `catppuccin-mocha`, `gruvbox`, `nord`,
`dracula`, `one-dark`, `rose-pine`, `kanagawa-wave`, `everforest-dark`,
`github-dark`, `solarized-light`, `catppuccin-latte`, `toxic-violet`,
`acid-rain`, `hyperdrive`, `magma-core`, and `mono`.

`mono` is for terminals with only the sixteen ANSI colours: it keeps a solid
selection bar and plain ASCII box drawing, where the others use a tinted bar
and rounded borders. `FLUXION_ASCII=1` asks for the plain drawing on any
palette. `<leader>ut` cycles palettes while the interface is open, so you can
see them rather than guess.

## `dry-run`

The same traversal as `apply` with mutation switched off — including the
probes, so an item that is already satisfied is listed as skipped rather than
as `would run`. On a converged host the summary reads `0 would run`.

```bash
fluxion dry-run -c workstation.yaml
fluxion dry-run --phase base --format json
```

A step guarded by `when: commands:` on a tool an earlier step would install is
shown as skipped `(yet; asked again when an apply gets here)`: a preview
installs nothing, so it cannot know.

It takes `apply`'s options, writes no state and no run log, and never exits
75.

A separate command rather than a flag alias, because it is the one people
reach for first and it should not be one character away from a real run.

For the kinds that delegate to another tool — `dotfiles-apply`, `nerd-fonts`,
`binstaller-profile` — the dry run executes that tool's own read-only plan and
prints it under the item: every link and every file a force-link would
replace, every font family, every binary and `sudo` symlink. A plan the tool
rejects fails the item and the command exits non-zero.

## `plan`

The execution plan, without touching the host. Each item is marked with what
an `apply` would do with it on this machine — `would run`, `up to date`,
`unknown` (its probe could not answer) or `skipped: when.<reason>` — and the
text view ends with a tally:

```text
Plan: 3 to run · 41 up to date · 0 unknown
```

```bash
fluxion plan
fluxion plan --format json | jq '.phases[].name'
fluxion plan --no-probe --format tree
```

```text
--format=FORMAT   text (default), table, tree, json
--no-probe        Do not ask the host: list every item as declared
--profile=NAME    State name [default: the profile's metadata.name]
```

The `tree` format lists structure only.

The plan is of the profile as Fluxion reads it: steps written in shorthand
appear under their generated names, overlays have been merged in, and what a
`when`, an `enabled: false` or an unmatched overlay left out is listed under
"Skipped entries" with the reason. A package declared `state: absent` is
listed as `remove NAME`.

The JSON document opens with `profileName` and `configPath`, like every other
report, and each item carries the `key` and `type` that `status`, `diff` and
`apply --format json` use for it.

## `render`

The profile as one document: every file read, overlays merged, shorthand
expanded.

```bash
fluxion render -c ~/.config/fluxion/
fluxion render -c base.yaml -c laptop.yaml > merged.yaml
```

```text
--no-origins   Leave out the leading comment
```

The output is a single long-form `WorkstationProfile` and is itself a valid
profile — `fluxion plan -c merged.yaml` plans the same steps. It starts with a
comment naming each document that was read, the overlays this machine skipped
and why, and the document every step came from:

```text
# Composed by fluxion render from:
#   base.yaml  WorkstationProfile workstation
#   laptop.yaml  ProfileOverlay laptop — skipped: when.chassis is desktop, needs laptop
# Steps:
#   packages/cli  (base.yaml)
```

Variables are not substituted: the output is the profile, not one machine's
reading of it, and a `${NPM_TOKEN}` stays a reference. The document is printed
even when it has errors — they follow on stderr and the exit code is 3 —
because seeing what a broken composition came to is the quickest way to find
out why.

## `schema`

The JSON Schema for profile files, for editor completion and inline
validation.

```bash
fluxion schema > ~/.config/fluxion/fluxion.schema.json
```

Takes no config file. The schema is generated from the tables the strict
parser enforces, so it accepts and rejects the same keys `validate` does;
[Editor support](config-schema.md#editor-support) has the modeline that makes
an editor use it.

## `status`

What is installed, missing, unknown, or drifted.

```bash
fluxion status
fluxion status --missing
fluxion status --summary --format json
```

```text
--summary         Only the aggregate counts
--missing         Only configured items that are missing
--state-only      Only state entries the profile no longer declares
--version-drift   Only items whose live version differs from state
--failed          Missing, unknown, and version-drift together
--exit-code       Exit 10 when the host does not match the profile
--format=FORMAT   text (default), json
--profile=NAME    State name [default: the profile's metadata.name]
```

The JSON document is `profileName`, `configPath`, `inSync`, `summary` and
`items`; `--summary` leaves `items` out.

The filters are not combinable: each answers one question, and intersecting
them produces a set nobody asked for.

An item whose probe could not answer is reported as **unknown**, not missing.
Absence of evidence is not evidence of absence.

`status` answers from the host as it is now wherever the host can be asked,
never from what the last run recorded — `fluxion state show` prints that,
phase outcomes included. The exception is an item that has no probe at all (a
command with neither a guard of its own nor a `probeCommand` on its step):
there is nothing to ask, so it is
**installed** with the detail `applied <date> (no probe; from state)` once an
apply has run it for its current content, and **missing** (`not applied yet`)
before — exactly the rule `apply` uses to decide whether to run it. A
`system-update` is **installed** with `runs on every apply`. Steps whose
`when` does not hold on this host right now are left out. An
`assert` is answered by running its check, with the step's own shell and
working directory, for at most 60 seconds: one that holds is **installed**
(`check passes`), one that fails is **missing** with the profile's `message`
as its detail, and one that runs out of time is **unknown**. So
`status --failed` lists the guards that fail today and none of the ones that
hold. `apply` does not probe an assert first; it runs it once, as the step.

An item that is on the host and recorded under content that has since changed
— a delegated tool's config edited after it was applied, a `binstaller-profile`
with a new version — is **missing** with the detail `declared content changed
since it was applied`, whatever its probe finds: `apply` runs such an item
before asking the probe, and `status` says what `apply` will do.

Installed, missing, unknown, state-only and version-drift are the five
classifications, and the JSON `status` of an item is always one of them. In
the text view two kinds of item are worded for what they are: a package
declared `state: absent` is **absent** when it is gone and **to remove**
while it is still there, and an `assert` is **passing** or **failing**.

A state-only entry is a record of something an earlier run applied that the
profile no longer declares. `apply` leaves it alone; the text view says what
can be done about it — declare the package again with `state: absent` to
have it removed, or `fluxion state forget --item KEY` to drop the record and
keep what is installed.

## `diff`

Only what differs from this host, grouped by what would happen.

```bash
fluxion diff
fluxion diff --format json
fluxion diff --exit-code && echo "this machine matches its profile"
```

```text
--exit-code       Exit 10 when the host does not match the profile
--format=FORMAT   text (default), json
--profile=NAME    State name [default: the profile's metadata.name]
```

```text
Would apply:
  • ripgrep (package): not installed
  • install (shell_command): declared content changed since it was applied

Would remove:
  • remove tree (package_removal): still installed

Failing checks:
  • disk-is-encrypted (assert): check fails: the root filesystem must be on LUKS
```

What is pending is listed under what `apply` would do about it: **Would
apply**, **Would remove** for a package declared `state: absent`, and
**Failing checks** for an `assert` that does not hold, which no apply can
fix. Then **Only in state**, **Needs review** (a probe that could not answer)
and **Version drift**. With nothing to list, `diff` prints `No changes
detected.`; when state-only entries are all there is, it lists them and adds
`Nothing to apply: the host matches the profile.`

Without `--exit-code` both `diff` and `status` exit 0 whatever they find:
printing a difference is not a failure. With it, anything the profile
declares that is missing, unknown or drifted exits 10 — a code no failure
uses, so a profile that cannot be loaded (3) is never mistaken for a machine
in sync (0) or one that has drifted (10). State-only entries — records of
items the profile no longer declares — are listed but do not count: they are
nothing an `apply` would act on. The JSON document is `profileName`,
`configPath`, `inSync`, `summary` and `changes`, and `inSync` is the same
verdict.

## `explain`

The fields of a step kind, or why one phase or item of your profile would run
or skip.

```bash
fluxion explain pacman-packages   # fields and an example; needs no profile
fluxion explain when              # a part of the profile that is not a kind
fluxion explain --phase development
fluxion explain --item git
```

```text
--phase=NAME      Phase to explain
--item=KEY        Item key or display name to explain
--format=FORMAT   text (default), json
--profile=NAME    State name [default: the profile's metadata.name]
```

Exactly one of a kind or topic, `--phase`, or `--item`. A kind prints its
section of [the schema reference](config-schema.md), which is compiled into
the binary, so the terminal and the documentation cannot disagree. The topics
are `profile`, `target`, `policy`, `vars`, `phases`, `step`, `when` and
`sources`. A misspelt name is answered with the nearest one.

Items match on either their key or their display name, so whichever one
another command printed will work.

## `doctor`

Whether this host can run this profile.

```bash
fluxion doctor
fluxion doctor --format json
```

```text
--format=FORMAT   text (default), json
--profile=NAME    State name [default: the profile's metadata.name]
```

Checks the config, host detection, whether `sudo` can escalate without a
prompt, the state directory, free disk space, that a package mirror is
reachable, every command the profile's steps require, configured shells, and
that each delegated installer config exists. Any failing check exits 5, and a
check that is not a pass says what to do about it.

On Arch and its derivatives it also reads pacman's own state:

| Check | Fails or warns when |
|---|---|
| pacman lock | `/var/lib/pacman/db.lck` exists. A failure if no package manager is running — an interrupted run left it, and the fix is printed — a warning if one is. |
| pacman keyring | `/etc/pacman.d/gnupg` was never initialised. |
| keyring packages | A `*-keyring` package was last installed more than 120 days ago, so newer packages may fail signature checks. |
| package databases | The sync databases are missing or more than 14 days old, so installs can fail with 404. |

A command the profile itself installs — `flatpak` from a package step, used
by a later Flatpak step — is a warning, not a failure: that is what a fresh
machine looks like.

The host checks include the facts `when` rules match against — hostname, GPU
vendor, chassis, virtualization — as [`fluxion facts`](#facts) prints them.
`target os` fails when a selected step needs a package manager this host's
distribution does not have, and warns when the declared target merely differs
from the host.

The `sudo` line says what `apply` would find when it asks for root: ready
without a password, a password that will be asked for once on this terminal
or fetched from `SUDO_ASKPASS`, or — as a warning — a password with nowhere
to ask for it. `doctor` itself never prompts.

A delegated config that is missing is a warning rather than a failure: one is
routinely produced by an earlier phase of the same run, and this is the command
you run before any of that has happened. A required command is a warning for
the same reason when a step of the profile installs it — `paru` with an
`aur-helper` step, `flatpak` with a package step that lists `flatpak`.

Answering before a run rather than during one matters: a missing `flatpak`
found halfway through an apply has already left the machine half-configured.

## `lint`

Profile quality and safety advice. Never fails.

```bash
fluxion lint
fluxion lint --format json
```

Flags downloads piped into a shell, commands that look destructive, embedded
`sudo`, and manual checkpoints that can never be marked complete. A `commands`
or `shell-scripts` step with no `probeCommand` is noted as information, not a
warning: it runs once and is then trusted from state, and a probe would have
the host asked instead.

Separate from `validate` on purpose: that answers "would this run", which is a
yes/no with an exit code. This is advice.

## `validate`

Loads, maps, and checks the profile.

```bash
fluxion validate
fluxion validate --strict
fluxion validate --format json
```

Every diagnostic names the config path that caused it and the line and column
of the file it is written at, and all of them are reported at once:

```text
error spec.phases[0].steps[2].spec.submodules: must be true or false
        at line 37, column 17
        got '1'
```

A path that is not in the file — a required field that is missing — is placed
at the nearest thing around it that is. `--format json` carries `line` and
`column` on each issue. `--strict` also fails on warnings. For a profile
composed from several documents, each path is prefixed with the file it was
written in, the line is a line of that file, and overlays this machine skips
are validated as well. The other commands print the same positions when a
profile stops them.

## `list`

The steps a profile declares, with item counts.

```bash
fluxion list
fluxion list --format json
```

## `graph`

The phase dependency graph.

```bash
fluxion graph                    # Mermaid, for pasting into Markdown
fluxion graph --format dot | dot -Tpng > phases.png
fluxion graph --format json
```

## `kinds`

The kinds a phase step may declare, with the pre-install actions each package
kind accepts.

```bash
fluxion kinds
fluxion kinds --format json
fluxion kinds aur-packages        # that kind's fields and an example
```

`fluxion kinds KIND` (or `--describe KIND`) is the same answer as
`fluxion explain KIND`.

Takes no config file: the answer is a property of the build. It reads the same
registry `validate` checks against, so the documented list cannot drift from
the accepted one.

## `facts`

What Fluxion detected about this machine — the values every `when` rule is
judged against.

```bash
fluxion facts
fluxion facts --format json
```

```text
WHEN            MATCHES
distribution    cachyos, arch
os              arch
version         (not detected — matches nothing)
codename        (not detected — matches nothing)
architecture    amd64
hostname        thinkpad
gpu             amd
chassis         laptop
virtualization  none
```

Each row is a `when` field and every value it would match here, so the words in
the right-hand column are the ones to write in a guard. A fact that could not
be detected matches nothing. The JSON form is an object of string lists with
the same keys. `fluxion doctor` prints the same facts among its host checks.

Takes no config file. Setting `FLUXION_SYSFS_ROOT` to a directory makes the
hardware facts (`gpu`, `chassis`, and the VM half of `virtualization`) come
from that tree instead of `/sys` — and the CPU flags from a `cpuinfo` file in
it instead of `/proc/cpuinfo` — which is how to try a profile's hardware
guards on a machine that does not have the hardware:

```bash
FLUXION_SYSFS_ROOT=./fixtures/amd-laptop fluxion plan
```

## `spinners`

The animations the CLI and the TUI mark running work with.

```bash
fluxion spinners                 # animated gallery, four pages
fluxion spinners --page bars     # open on a particular page
fluxion spinners --list          # names and glyphs, no terminal needed
```

The gallery pages are `frames` (all twenty-one frame presets), `bars`,
`linear`, and `rings`; `←`/`→` or space moves between them and `q` quits.

Pick one with `FLUXION_SPINNER`:

```bash
FLUXION_SPINNER=moon fluxion apply
```

Off a terminal — piped, or in CI — the command prints the list instead, so it
still answers "what can I set that to?" without a TTY.

## `state`

What previous runs recorded, under `~/.local/share/fluxion` — one
`<metadata.name>.state.json` per profile.

```bash
fluxion state show
fluxion state show --format json
fluxion state path
fluxion state reset --force
fluxion state forget --item git --step core-tools --type package
fluxion state forget --phase base
fluxion state forget workstation --item git   # another profile's state, by name
fluxion state forget --item relogin           # arm an interrupt checkpoint again
```

Every `state` subcommand takes the state name — a profile's `metadata.name` —
as its first argument, or as `--profile=NAME`, the spelling `apply`, `status`
and `diff` use. Without one it uses the profile `-c` points at (or the
default config path), and `default` when that cannot be loaded. Two different
names, or any further argument, are refused rather than acted on for the
wrong profile.

`forget` refuses an ambiguous key rather than deleting several entries; qualify
it with `--step` and `--type`.

`reset` requires `--force` rather than prompting, so it stays usable from a
script without being one keystroke from disaster.

State files written by the Java implementation are read directly.

## `report`

A report from the recorded state.

```bash
fluxion report
fluxion report --format html > report.html
fluxion report --format json
fluxion report --profile workstation      # another profile's state, by name
```

```text
--format=FORMAT   markdown (default), html, json
--profile=NAME    State name [default: the metadata.name of the -c profile]
```

## `tools`

The external tools Fluxion delegates to — `dotbot`, `nerd-fonts-installer`,
`binstaller`.

```bash
fluxion tools list
fluxion tools install binstaller
```

`list` shows each tool's pinned version and where it would come from: a copy
already on `PATH`, Fluxion's cache (`~/.cache/fluxion/tools`), or a download.
`--format json` gives the same as `tools[].source`: `path`, `cache` or
`download`.

`install <tool>` downloads the pinned release, verifies it against the digest
Fluxion carries, and puts it in the cache. It does nothing when the tool is on
`PATH` or already cached, so it is safe to run again and works offline once
the tool is there. `apply` does the same on first use; `install` is for doing
it ahead of time, on a machine that will be offline later.

A tool already on `PATH` is used as-is and never replaced. Fluxion is a
bootstrapper, not a package manager for other people's tools.

`dry-run`, `status` and `diff` need the tools too, to show and check their
plans. They never write the cache: a tool that is neither on `PATH` nor cached
is downloaded to a scratch directory for the length of the command.

## `pin`

Computes, checks and refreshes the pins a profile carries: the `sha256` of every
remote script (`toolchain`, `oh-my-zsh`, `shell-scripts` items with a `url`) and,
with `--upgrade`, the commits: `oh-my-zsh`, its plugins and themes, and every
`git-repo` checkout.

```bash
fluxion pin https://sh.rustup.rs        # print the sha256 of a URL
fluxion pin -c profile.yaml             # compare every pin with what is served now
fluxion pin -c profile.yaml --write     # rewrite the pins that changed
fluxion pin -c profile.yaml --upgrade   # also compare commits with upstream HEAD
```

```
rustup installer  changed
    https://sh.rustup.rs
    pinned sha256: 6c30b75a75b28a96fd913a037c8581b580080b6ee9b8169a3c0feb1af7fe8caf
    served sha256: ebecdaf415e016c8f33721c5f8fddcd6bfb50e35a571113ff581baa9de4283a1
sdkman installer  current

2 pins checked: 1 changed, 0 could not be checked
Read what changed upstream, then: fluxion pin -c profile.yaml --write
```

Nothing that is fetched is run. `pin` exits 0 when every pin is current, 10
when one is out of date and `--write` was not given — the code `diff
--exit-code` uses for "there is a difference", so a scheduled check can tell
it from a crash — and 5 when a source could not be reached.

`--write` edits the profile as text: only the digests and commits change, and
comments and layout are kept. A new step can be written with a placeholder and
filled in the same way:

```yaml
sha256: "0000000000000000000000000000000000000000000000000000000000000000"
```

Quote it — bare, YAML reads sixty-four zeros as the number 0. The placeholder
for a commit is forty zeros. When the same value is pinned in several steps the
occurrences are matched to the steps in order; if the file contains the value
more often than it is pinned (in a comment, say), `pin` leaves those alone and
prints what to set by hand.

Writing a new digest is you saying you read the new script. `pin` reports that
something changed; it cannot tell you whether the change is one you want.

`--upgrade` is how a pinned checkout follows its upstream. A `git-repo` `ref`
is always a commit, and no apply moves it; `pin --upgrade` asks each
repository what its default branch is at now, and `--write` puts the answer in
the profile, where the change is a diff you can read before the next apply
acts on it:

```
tpm checkout ~/.tmux/plugins/tpm  changed
    https://github.com/tmux-plugins/tpm
    pinned commit: 99469c4a9b1ccf77fade25842dc7bafbc8ce9946
    served commit: e261deb1b47614eed3400089ce7197dc68acc4eb
```

Steps a `when` guard excludes on this host are not checked.

## `generate`

A starter profile for this machine.

```bash
fluxion generate                          # ~/.config/fluxion/default.yaml
fluxion generate --os fedora --preset developer --output starter.yaml
fluxion generate --output - | less        # to stdout
```

```text
--os=NAME           auto (default), fedora, arch, opensuse, debian
--preset=NAME       minimal (default), developer, desktop
--name=NAME         The new profile's metadata.name [default: starter]
-o, --output=PATH   Where to write it, or - for stdout
                    [default: ~/.config/fluxion/default.yaml]
--force             Overwrite an existing file
```

Missing directories on the way to the output are created, private to you. An
existing file is never overwritten without `--force`. `--profile=NAME` is
still read as `--name`, for scripts written before the two were told apart.

The `desktop` preset installs Firefox from Flathub, and brings what that
needs: the `flatpak` package and the Flathub remote, declared under
`spec.sources` with its checksum.

Deliberately free of personal defaults: it produces something to read and
edit, not something to run unexamined.

## `snapshot`

A read-only inventory of this host.

```bash
fluxion snapshot | jq .foreignPackages    # to stdout
fluxion snapshot --output snapshot.json
```

```text
-o, --output=PATH   Where to write it; stdout when left out or -
--force             Overwrite an existing file
```

Records `/etc/os-release` fields, detected package managers, installed package
names, Flatpak apps, the default shell, and which common tools are present.
`packages` is everything installed, dependencies included; `explicitPackages`
and `foreignPackages` are the two lists a profile is written from — what was
asked for, split into what the repositories provide and what they do not.

It does not read shell history, dotfile contents, or credentials: a snapshot is
something people paste into issues.

## `import`

Turns what is installed into a profile.

```bash
fluxion import all                        # ~/.config/fluxion/default.yaml
fluxion import packages --output packages.yaml
fluxion import flatpaks --output - | less
```

```text
-o, --output=PATH   Where to write it, or - for stdout
                    [default: ~/.config/fluxion/default.yaml]
--force             Overwrite an existing file
--from-host         Accepted for older scripts; the host is the only source
```

| Subcommand | What it writes |
|---|---|
| `all` | Packages and Flatpak apps, as two phases of one profile |
| `packages` | The package steps alone |
| `flatpaks` | One `flatpak-packages` step per remote the apps came from |

The output is a complete profile that validates as it stands, and on the
machine it was read from `diff` reports nothing to do.

On Arch the packages are split by where they can be installed from. The
explicitly installed packages the repositories provide (`pacman -Qqen`) go in
a `pacman-packages` step. The explicitly installed foreign ones
(`pacman -Qqem` — the AUR, a local build) go in an `aur-packages` step naming
the helper that is installed, paru before yay, behind an `aur-helper` step
that installs that helper on a machine without one. Where the helper is itself
a foreign package (`paru-bin` on plain Arch), it is the `aur-helper` step's
`package` and is left out of the list. With no helper installed the step
could not run, so it is written commented out, with the reason above it.
Dependencies are never listed.

Review it before applying: an import lists everything, including what you
installed once to try.

`import flatpaks` reads the system-wide and the per-user installation
separately and writes a `flatpak-packages` step for each one that has
applications, with its `scope` and a remote of that installation, so applying
the result puts every application back where it was.

## `registry`

Profiles shared through a git repository, installed by id.

```bash
fluxion registry add https://github.com/you/fluxion-profiles
fluxion remote-ls
fluxion registry install workstation --with-requires
fluxion registry status
fluxion registry sync
```

| Subcommand | What it does |
|---|---|
| `add <url>` | Configure a registry and clone it |
| `list` | The configured registries |
| `remove <name>` | Forget one (`--purge` also deletes what it installed) |
| `sync [name]` | Fetch the latest, and say what changed upstream |
| `ls [name]` | What the registry offers |
| `show <id>` | One configuration in detail, including the profile itself |
| `install <id>` | Install it to `~/.config/fluxion/registries/<registry>/<id>.yaml` |
| `uninstall <id>` | Remove an installed configuration |
| `edit <id>` | Open the installed copy in `$EDITOR`, then validate it |
| `status` | How installed configurations compare to the registry |
| `publish` | Send local edits back to the registry |
| `init [dir]` | Scaffold a registry repository |

The git clone lives in the cache directory and is disposable; installed
configurations live under the config directory and are yours. `sync` refreshes
the first and never touches the second.

Installing never applies anything. It writes a file and stops.

Full reference, including the manifest format: [docs/registry.md](registry.md).

## `remote-ls`

The top-level spelling of `registry ls`, because it is the first thing anyone
reaches for.

```bash
fluxion remote-ls
fluxion remote-ls work                  # the registry called work
fluxion remote-ls --search editor
fluxion remote-ls --all --format json
```

The registry is named as the argument; the other `registry` subcommands take
an entry's id there and the registry as `--registry=NAME`.

```text
--search=TEXT    Match id, name, description, or tag
--installed      Only what is already installed
--all            Include entries written for other distributions
--format=FORMAT  text (default), json
```

## `completion`

A completion script for your shell, printed by the binary so it always
matches the binary.

```bash
fluxion completion zsh > ~/.zfunc/_fluxion     # with fpath+=~/.zfunc before compinit
source <(fluxion completion zsh)               # or from ~/.zshrc, after compinit
source <(fluxion completion bash)              # in ~/.bashrc
fluxion completion fish > ~/.config/fish/completions/fluxion.fish
```

Without an argument it writes the script for `$SHELL`. The script completes
commands, subcommands, every flag of each, the values of flags that have a
fixed set (`--format`, `--preset`), file names where a flag takes a path, and
kind names for `kinds` and `explain`. It is generated from the option parsers
the commands run, so a new flag is completed the day it is added.
