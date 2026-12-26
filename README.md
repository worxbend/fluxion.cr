<p align="center">
  <b>Fluxion</b><br>
  Turn a fresh Linux machine into your machine.<br>
  One YAML file. One preview. One run. CLI or TUI.
</p>

<p align="center">
  <a href="https://github.com/worxbend/fluxion.cr/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/worxbend/fluxion.cr/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="Crystal" src="https://img.shields.io/badge/Crystal-1.21-000000?logo=crystal&logoColor=white">
  <img alt="Linux" src="https://img.shields.io/badge/Linux-workstation%20bootstrap-2ea44f?logo=linux&logoColor=white">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-blue">
</p>

---

## What it is

You write a YAML profile describing the machine you want. Fluxion shows you
exactly what it would do, then does the parts that make sense for the host it
is running on. It is built for Arch Linux and CachyOS, and that is where it is
tested by applying real profiles to real systems. It also has kinds for
Fedora, Debian and Ubuntu, and openSUSE; those are covered by unit tests
only — [docs/quality.md](docs/quality.md) says exactly what is proven where.

```bash
fluxion validate -c workstation.yaml   # is this profile sound?
fluxion dry-run  -c workstation.yaml   # what would it do?
fluxion apply    -c workstation.yaml   # do it
```

Nothing is guessed. Every remote artifact is pinned and verified before it
runs, every privileged step is explicit, and a preview describes the same
commands the real run executes — because both are produced by the same code.

## Why

Fresh machines are exciting for about five minutes. Then you remember you need
Git, Zsh, Docker, Flatpak apps, `kubectl`, Rust, fonts, dotfiles, shell setup,
and that one command you always forget.

Fluxion makes that repeatable without turning your dotfiles repo into a pile of
shell scripts nobody dares change.

## Install

```bash
curl --proto '=https' --tlsv1.2 -sSfL https://worxbend.github.io/fluxion.cr/install.sh | sh
```

The script resolves the latest release, verifies its published SHA-256 before
writing anything, and installs to `~/.local/bin/fluxion`. It does not touch
your shell startup files.

Piping a script to a shell means trusting whatever served it. Read it first if
you would rather:

```bash
curl --proto '=https' --tlsv1.2 -sSfL https://worxbend.github.io/fluxion.cr/install.sh -o install.sh
less install.sh && sh install.sh
```

### From source

```bash
git clone https://github.com/worxbend/fluxion.cr
cd fluxion.cr
shards install
shards build --release
./bin/fluxion --help
```

Requires Crystal 1.21 or newer.

## A small profile

For Arch or CachyOS, the whole file:

```yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: my-laptop
spec:
  steps:
    - pacman-packages: [git, curl, jq, zsh, docker]
    - aur-helper: {helper: paru}
    - aur-packages: {packageManager: paru, packages: [visual-studio-code-bin]}
    - systemd-unit: [docker.service]
    - user-groups: [docker]
    - name: debloat
      pacman-packages: {state: absent, packages: [nano]}
```

A step is a kind and what it applies to. A package list installs in one
transaction, and one package per process when that fails, so one bad name
never loses the rest of the list.

`fluxion apply` converges: it asks the machine before it runs anything and
skips what is already there, so applying a profile twice does nothing the
second time, and applying it after removing a package puts the package back.
`--force` runs everything regardless.

The same file can be written out in full, which is where phases, their
order and each step's options go:

```yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: my-laptop
spec:
  target:
    os:
      distribution: arch
  phases:
    - name: base
      steps:
        - name: core-tools
          kind: pacman-packages
          spec:
            packages: [git, curl, jq, zsh]

    - name: development
      dependsOn: [base]
      steps:
        - name: binaries
          kind: binstaller-profile
          when: {chassis: laptop}
          spec:
            config: ./binstaller.yaml
```

Phases run in the order they are written, each after the phases it depends
on, and a phase whose dependency failed on a required step is reported as
blocked rather than silently skipped. Steps carry
`when` rules, so one profile can do the right thing on a laptop and a desktop,
or on Arch and on Fedora — `dnf-packages`, `apt-packages` and
`zypper-packages` are kinds like `pacman-packages`. See
[docs/config-schema.md](docs/config-schema.md).

`fluxion apply -c ~/dotfiles/fluxion/` reads every YAML file in a directory as
one profile: a base plus `ProfileOverlay` documents that add packages, switch
steps off or change variables on the machines their `when` selects —
`chassis: laptop`, `gpu: nvidia`, `hostname: tower`.
[`examples/composed/`](examples/composed) is a small working example,
`fluxion render` prints what a composition comes to, and `fluxion schema`
gives your editor completion for all of it.

[`examples/cachyos-workstation/`](examples/cachyos-workstation) is the whole
of a real workstation written that way — a hundred packages, seven toolchain
installers, Flatpak applications, dotfiles, fonts — with a README on running
it on a fresh install. The test suite previews it on every run and applies it
start to finish in a container before a release, and it is the one to start
from.

## Commands

| Command | What it does |
|---|---|
| `apply` | Make the host match a profile; safe to repeat |
| `dry-run` | The same traversal with mutation switched off |
| `plan` | The execution plan, as text, table, tree, or JSON |
| `status` | What is installed, missing, unknown, or drifted |
| `diff` | Only what differs from this host |
| `explain` | A kind's fields and an example, or why one phase or item would run or skip |
| `doctor` | Is this host ready for this profile? |
| `lint` | Profile quality and safety advice |
| `validate` | Would this profile run at all? |
| `list` | The steps a profile declares |
| `graph` | The phase dependency graph (Mermaid, DOT, JSON) |
| `kinds` | The kinds a phase step may declare |
| `facts` | The host facts `when` rules match against |
| `render` | The profile as one document, after overlays and shorthand |
| `schema` | The JSON Schema for profile files, for editors |
| `state` | Inspect and edit what previous runs recorded |
| `report` | Render a report from that state |
| `tools` | The external tools Fluxion delegates to |
| `pin` | Compute and refresh the digests of pinned installer scripts |
| `generate` | A starter profile for this machine |
| `snapshot` | A review-required inventory of this host |
| `import` | Turn what is installed into a profile |
| `registry` | Install profiles shared through a git repository |
| `remote-ls` | List what a registry offers |
| `spinners` | Preview the animations that mark work in flight |
| `completion` | A completion script for bash, zsh or fish |

Full reference: [docs/commands.md](docs/commands.md).

### The terminal UI

With a real terminal on both ends, `apply` and `dry-run` open a full-screen
interface instead of printing lines.

You get a fold tree of phases and their steps to select from — with a pane
beside it showing what each row would actually do — then a live view of the run
with a real progress bar, a spinner on whatever is in flight, and the command
output of every step. If a previous run finished part of the profile, the
selector offers to skip that rather than doing it silently.

Everything is driven from the keyboard, with Vim motions, folds, a `space`
leader and a which-key menu. Press `?` for the full list. `FLUXION_THEME` picks
one of eighteen colour palettes, `FLUXION_ASCII=1` drops to plain characters
for a terminal that cannot draw the rest, and `--no-tui` skips the interface
altogether — which happens automatically in CI or a pipe.

See [the terminal UI](docs/commands.md#the-terminal-ui) for the keys and the
palettes.

### Shared profiles

Profiles you want on more than one machine can live in a git repository and be
installed by id:

```bash
fluxion registry add https://github.com/you/fluxion-profiles
fluxion remote-ls
fluxion registry install workstation
```

Installing writes a file and stops — running it stays a separate, deliberate
step. See [docs/registry.md](docs/registry.md).

## What it will not do

These are deliberate, and each has a reason:

- **It will not run unverified bytes it fetched itself.** Every download
  Fluxion makes is HTTPS-only with no URL credentials, re-validated after each
  redirect, size-bounded while streaming, and digest-checked before use. That
  covers the toolchain and oh-my-zsh installers, repository signing keys, and
  the delegated tools themselves — a release asset that is not in Fluxion's
  pinned digest catalog is not installed.
- **It will not pretend to verify what it delegates.** Installing binaries is
  binstaller's job and installing fonts is nerd-fonts-installer's, and each
  reads its own config. Fluxion verifies the tool, then runs it; the checksums
  for what *it* installs live in that tool's profile. Set
  `spec.policy.mode: strict` in a binstaller profile to get back a hard refusal
  of missing checksums and mutable URLs — `fluxion lint` says so when it is
  absent. A copy of one of these tools already on `PATH` is used as-is and
  never replaced, so it is yours to trust.
- **It will not trust `PATH` for anything privileged.** A `sudo` step becomes
  `sudo -n -- <resolved target>`, where the target is a real path under a
  root-owned system directory with no writable ancestor.
- **It asks for your sudo password once, or not at all.** Before anything
  changes it works out whether the selected steps need root; if they do and
  sudo wants a password, sudo asks for it once and the session is kept alive
  for the whole run. With nobody to ask it stops, exit 77, having changed
  nothing. Fluxion never sees the password. See
  [docs/privileges.md](docs/privileges.md).
- **It will not apply as root** unless told to. There is no safe way to drop
  back to your account for the steps that must not be root-owned;
  `--allow-root` is for a root login that means root.
- **It will not prompt mid-run.** Items marked `confirm` need `--yes` up front.
  A run that waits for input is a run that hangs unattended. A command of
  yours that stops to ask the terminal for something anyway — a `sudo` nobody
  declared — is ended and reported within seconds, not left waiting.
- **It will not guess.** An unanswerable probe reports *unknown*, not
  *missing*: absence of evidence is not evidence of absence, and reinstalling
  on that basis would be wrong.

## Documentation

- [Command reference](docs/commands.md)
- [Config schema](docs/config-schema.md)
- [Privileges](docs/privileges.md)
- [Registries](docs/registry.md)
- [Architecture](docs/architecture.md)
- [Development](docs/development.md)
- [What is tested, and how](docs/quality.md) — which behaviour is proven on a
  real system, which only by unit specs, and which not at all
- [Changelog](CHANGELOG.md)

Example profiles live in [`examples/`](examples). Start with
[`examples/cachyos-workstation/`](examples/cachyos-workstation): a complete
workstation, split into short files, with its own README. The single-file
`workstation-*.yaml` profiles show the same kinds for Fedora, Ubuntu and
openSUSE.

## Relationship to the Java implementation

Fluxion began as a Java 25 / Mill / GraalVM project. This is a ground-up
Crystal reimplementation of the same product: the same command surface, the same
trust rules, and the same idea of what a profile describes.

State files written by the Java version are read directly, and `apply` asks
the machine before it installs anything, so upgrading does not mean
reinstalling what you already have. Profiles are written differently — the [migration
page](https://github.com/worxbend/fluxion.cr/wiki/Migrating-from-Java) maps the
old fields onto the current ones.

## Contributing

Small, boring improvements are welcome: clearer docs, more distro examples,
better validation messages, more installer kinds, sharper TUI details, safer
execution edges.

```bash
./dev check     # formatting, lints, specs and a static build, in Docker
./dev e2e       # every scenario: real profiles applied in CachyOS containers
```

Both must be clean; neither needs a Crystal toolchain on your machine, and
nothing is ever applied to it. See [docs/development.md](docs/development.md).

## Licence

MIT.
