# Command reference

Fluxion is built around a read-first workflow. The safe commands come first
and the one that changes anything comes last:

```bash
fluxion generate --output ~/.config/fluxion/default.yaml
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
-c, --config=PATH   Profile file or directory; repeat to add overlays
                    [default: ~/.config/fluxion/default.yaml]
    --no-tui        Plain stdout instead of the terminal UI
-v, --verbose       More detail, including backtraces on unexpected errors
    --color         Force colour
    --no-color      Disable colour
-h, --help          Help for a command
-V, --version       Version
```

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

## Environment

| Variable | Effect |
|---|---|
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
--allow-foreign-steps     Run steps whose package manager this host does not use
```

With a real terminal on both ends, `apply` opens the selector first — see
[the terminal UI](#the-terminal-ui). Use `--no-tui` for plain output, which
happens automatically in CI or a pipe.

`apply` refuses to run as root: there is no safe way to drop back to your
account for the steps that must not be root-owned.

Items marked `confirm` need `--yes`. Fluxion does not prompt for them in
either mode — a run that waits for input is a run that hangs unattended.

`apply` also refuses a profile written for another distribution: if a step
that is selected on this host installs with a distribution package manager the
host does not have (a `dnf-packages` step on Arch), nothing runs, the steps are
named, and the exit code is 3. Guard those steps with
`when: {distribution: ...}`, or pass `--allow-foreign-steps` to run them
anyway. `dry-run` still previews such a profile.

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
```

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

The plan is of the profile as Fluxion reads it: steps written in shorthand
appear under their generated names, overlays have been merged in, and what a
`when`, an `enabled: false` or an unmatched overlay left out is listed under
"Skipped entries" with the reason. A package declared `state: absent` is
listed as `remove NAME`.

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
--format=FORMAT   text (default), json
```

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
```

## `explain`

Why one phase or item would run or skip.

```bash
fluxion explain --phase development
fluxion explain --item git
```

Exactly one of `--phase` or `--item`. Items match on either their key or their
display name, so whichever one another command printed will work.

## `doctor`

Whether this host can run this profile.

```bash
fluxion doctor
```

Checks the config, host detection, the state directory, `sudo`, every command
the profile's steps require, configured shells, and that each delegated
installer config exists. Any failing check exits 5.

The host checks include the facts `when` rules match against — hostname, GPU
vendor, chassis, virtualization — as [`fluxion facts`](#facts) prints them.
`target os` fails when a selected step needs a package manager this host's
distribution does not have, and warns when the declared target merely differs
from the host.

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
reported at once. `--strict` also fails on warnings. For a profile composed
from several documents, each path is prefixed with the file it was written in,
and overlays this machine skips are validated as well.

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
```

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
from that tree instead of `/sys`, which is how to try a profile's hardware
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
fluxion generate --output ~/.config/fluxion/default.yaml
fluxion generate --os fedora --preset developer --output starter.yaml
```

```text
--os=NAME         auto (default), fedora, arch, opensuse, debian
--preset=NAME     minimal (default), developer, desktop
--profile=NAME    Profile name [default: starter]
--output=PATH     Where to write it (required)
--force           Overwrite an existing file
```

Deliberately free of personal defaults: it produces something to read and
edit, not something to run unexamined.

## `snapshot`

A read-only inventory of this host.

```bash
fluxion snapshot --output snapshot.json
```

Records `/etc/os-release` fields, detected package managers, installed package
names, Flatpak apps, the default shell, and which common tools are present.

It does not read shell history, dotfile contents, or credentials: a snapshot is
something people paste into issues.

## `import`

Turns what is installed into a profile.

```bash
fluxion import packages --from-host --output packages.yaml
fluxion import flatpaks --from-host --output flatpaks.yaml
```

The output is a complete, valid profile — so it can be validated and previewed
immediately — and the phase inside it lifts straight into an existing profile.

Review it before applying. On Arch it lists explicitly installed packages only,
because a fragment enumerating every transitive dependency is unusable.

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
