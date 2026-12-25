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
-c, --config=FILE   Profile path; see "Which profile" below
    --no-tui        Plain stdout instead of the terminal UI
-v, --verbose       More detail, including backtraces on unexpected errors
    --color         Force colour
    --no-color      Disable colour
-h, --help          Help for a command
-V, --version       Version
```

Global options are accepted on either side of the command:
`fluxion -c work.yaml apply` and `fluxion apply -c work.yaml` are the same.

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
| 10 | `diff --exit-code` or `status --exit-code` found a difference — an answer, not an error |
| 75 | Stopped at an explicit checkpoint — not a failure |
| 130 | Stopped at a safe boundary after an interrupt |

---

## `apply`

Executes a profile.

```bash
fluxion apply -c workstation.yaml
fluxion apply --phase base --phase desktop
fluxion apply --from-phase development --skip-already-installed
```

```text
--dry-run                 Show what would happen, change nothing
--phase=NAME              Run only these phases (repeatable, or comma-separated)
--from-phase=NAME         Start from this phase, skipping earlier ones
-y, --yes                 Approve items that declared confirm
--skip-already-installed  Skip work state or a probe says is done
--re-probe                Ignore saved state; trust only live probes
--probe-only              Probe and report, install nothing
--show-output             Echo each command's own output
--profile=NAME            State profile name [default: default]
--format=FORMAT           text (default), json, ndjson
```

`--phase` or `--from-phase` naming a phase the profile does not have exits 2
before anything runs.

### What a run prints

Each item is one line. A success stays one line; a command's own output is
shown only with `--show-output`. A failure is followed, with no flag needed, by
the command that failed and the last twenty lines it printed:

```text
[PHASE] base
  core-tools
    ▸ git ... ✔ ok (3.2s)
    ▸ no-such-package ... ✘ failed (exit 1)
        $ sudo pacman -S --noconfirm no-such-package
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
| unchanged | Items found already in place, including every item of a phase left alone because nothing about it changed since a run that completed it (`[SKIP] name unchanged since the last run`) |
| skipped | Entries a `when` excluded on this host |
| failed | Items that failed; the phases they failed and the phases that waited on those are listed below |

A dry run shows `would run` in place of `changed`. A wait for another process
holding the package manager's lock is always shown, so it cannot be mistaken
for a hang.

### The run log

Every `apply` that may change the host writes a log to
`$XDG_STATE_HOME/fluxion/runs/` (`~/.local/state/fluxion/runs/`), mode 0600:
every phase, step and item, every line a command printed, and every outcome
with its exit code. Its path is printed when the run failed (always with
`-v`), after the terminal UI as well as in plain mode — when the UI closes,
the summary, the failed items with their command and output, and the log path
are left on the normal screen. The newest fifty logs are kept. A dry run
writes none.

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
print for it.

A run with a failed item exits 5 even when it also reached a checkpoint: 75
tells a wrapper to carry on after the next login, and it must not do that over
a failed step.

With a real terminal on both ends, `apply` opens the selector first — see
[the terminal UI](#the-terminal-ui). Use `--no-tui` for plain output, which
happens automatically in CI or a pipe.

`apply` refuses to run as root: there is no safe way to drop back to your
account for the steps that must not be root-owned.

Items marked `confirm` need `--yes`. Fluxion does not prompt for them in
either mode — a run that waits for input is a run that hangs unattended.

The first Ctrl-C asks for a clean stop at the next item boundary and records
where to resume; the second exits immediately.

## The terminal UI

`apply` and `dry-run` open a full-screen interface when both stdin and stdout
are a terminal. It has two screens, and everything on both is driven from the
keyboard.

### Choosing what to run

The profile is drawn as a fold tree: phases, with their steps underneath.
Everything starts selected, because the common case is running the profile as
written — the selector exists to take things out of that.

- The pane on the right shows what the highlighted row would actually do: a
  step's items, or a phase's steps.
- A phase with only some of its steps selected is marked `[◼]` rather than
  `[✔]`, so the checkbox never claims more than is true.
- If a previous run of this profile finished some phases, the header says so
  and `R` deselects them. A phase only counts as finished while its
  configuration is unchanged — the same rule the executor uses, so editing a
  package list makes the phase run again.

### Watching it run

The left pane is the same tree, filling in as the run walks it. The right pane
is command output: the live tail of the whole run, or one step's own output
once you pin it with `enter`.

The progress bar is a real fraction, not a sweep — by the time the run starts,
the selector has counted every item it will touch, so the bar can say how much
is behind you and roughly how long is left.

`q` means "stop after the current item" while the run is going and "close this"
once it is over. The screen is held after the run finishes, so the summary and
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
| `q` | Leave, or stop the run |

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

The same traversal as `apply` with mutation switched off.

```bash
fluxion dry-run -c workstation.yaml
fluxion dry-run --phase base --format json
```

It takes `apply`'s options, writes no state and no run log, and never exits
75.

A separate command rather than a flag alias, because it is the one people
reach for first and it should not be one character away from a real run.

## `plan`

The execution plan, without touching the host.

```bash
fluxion plan --format tree
fluxion plan --format json | jq '.phases[].name'
```

```text
--format=FORMAT   text (default), table, tree, json
```

The JSON document opens with `profileName` and `configPath`, like every other
report, and each item carries the `key` and `type` that `status`, `diff` and
`apply --format json` use for it.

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
--exit-code       Exit 10 when anything differs from the profile
--format=FORMAT   text (default), json
--profile=NAME    State profile name [default: default]
```

The JSON document is `profileName`, `configPath`, `inSync`, `summary` and
`items`; `--summary` leaves `items` out.

The filters are not combinable: each answers one question, and intersecting
them produces a set nobody asked for.

An item Fluxion could not check is reported as **unknown**, not missing.
Absence of evidence is not evidence of absence, and reinstalling on that basis
would be wrong.

`status` answers from the host as it is now, never from what the last run
recorded — `fluxion state show` prints that, phase outcomes included. An
`assert` is answered by running its check, with the step's own shell and
working directory, for at most 60 seconds: one that holds is **installed**
(`check passes`), one that fails is **missing** with the profile's `message`
as its detail, and one that runs out of time is **unknown**. So
`status --failed` lists the guards that fail today and none of the ones that
hold. `apply` does not probe an assert first; it runs it once, as the step.

## `diff`

Only what differs from this host, grouped by what would happen.

```bash
fluxion diff
fluxion diff --format json
fluxion diff --exit-code && echo "this machine matches its profile"
```

```text
--exit-code       Exit 10 when anything differs from the profile
--format=FORMAT   text (default), json
--profile=NAME    State profile name [default: default]
```

Without `--exit-code` both `diff` and `status` exit 0 whatever they find:
printing a difference is not a failure. With it, a difference exits 10 — a
code no failure uses, so a profile that cannot be loaded (3) is never mistaken
for a machine in sync (0) or one that has drifted (10). The JSON document is
`profileName`, `configPath`, `inSync`, `summary` and `changes`.

## `explain`

The fields of a step kind, or why one phase or item of your profile would run
or skip.

```bash
fluxion explain pacman-packages   # fields and an example; needs no profile
fluxion explain when              # a part of the profile that is not a kind
fluxion explain --phase development
fluxion explain --item git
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

A delegated config that is missing is a warning rather than a failure: one is
routinely produced by an earlier phase of the same run, and this is the command
you run before any of that has happened.

Answering before a run rather than during one matters: a missing `flatpak`
found halfway through an apply has already left the machine half-configured.

## `lint`

Profile quality and safety advice. Never fails.

```bash
fluxion lint
fluxion lint --format json
```

Flags downloads piped into a shell, commands that look destructive, embedded
`sudo`, steps with no observable footprint and no `probeCommand`, and manual
checkpoints that can never be marked complete.

Separate from `validate` on purpose: that answers "would this run", which is a
yes/no with an exit code. This is advice.

## `validate`

Loads, maps, and checks the profile.

```bash
fluxion validate
fluxion validate --strict
fluxion validate --format json
```

Every diagnostic names the config path that caused it, and all of them are
reported at once. `--strict` also fails on warnings.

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

What previous runs recorded, under `~/.local/share/fluxion`.

```bash
fluxion state show
fluxion state show --format json
fluxion state path
fluxion state reset --force
fluxion state forget --item git --step core-tools --type package
fluxion state forget --phase base
fluxion state forget workstation --item git   # a profile other than "default"
```

Every `state` subcommand takes the profile name as its first argument and falls
back to `default`; `forget` also accepts it as `--profile=NAME`, and refuses two
different names or any further argument rather than acting on the wrong profile.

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
```

## `tools`

The external tools Fluxion delegates to — `dotbot`, `nerd-fonts-installer`,
`binstaller`.

```bash
fluxion tools list
fluxion tools install binstaller
```

`list` shows each tool's pinned version and where it would come from: a copy
already on `PATH`, Fluxion's cache, or a download.

A tool already on `PATH` is used as-is and never replaced. Fluxion is a
bootstrapper, not a package manager for other people's tools.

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
--profile=NAME      Profile name [default: starter]
-o, --output=PATH   Where to write it, or - for stdout
                    [default: ~/.config/fluxion/default.yaml]
--force             Overwrite an existing file
```

Missing directories on the way to the output are created, private to you. An
existing file is never overwritten without `--force`.

Deliberately free of personal defaults: it produces something to read and
edit, not something to run unexamined.

## `snapshot`

A read-only inventory of this host.

```bash
fluxion snapshot --output snapshot.json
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
the helper that is installed, paru before yay. With no helper installed that
step could not run, so it is written commented out, with the reason above it.
Dependencies are never listed.

Review it before applying: an import lists everything, including what you
installed once to try.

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
fluxion remote-ls --search editor
fluxion remote-ls --all --format json
```

```text
--registry=NAME  Which registry to use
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
