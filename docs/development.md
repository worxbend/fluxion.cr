# Development

## Getting set up

```bash
git clone https://github.com/worxbend/fluxion.cr
cd fluxion.cr
./dev check
```

The host needs Docker and bash, and no Crystal toolchain: `./dev` runs
everything in containers. It is what CI's end-to-end job uses and the quickest
way to a working setup on a new machine.

## The loop

```bash
./dev check             # format check, ameba, specs, static build
./dev spec spec/executor -e "pacman"
./dev fmt --fix
./dev build             # .dev/bin/fluxion — static, runs on any Linux
./dev e2e               # the end-to-end scenarios
./dev all               # check + e2e
./dev shellcheck        # the harness's own scripts
./dev help
```

`./dev check` must be clean before a commit, and `./dev e2e` before a change
to what happens on a real machine is called done. The specs run in well under
a minute because nothing in them spawns a package manager.

With Crystal 1.21 or newer installed, the same four checks are `crystal tool
format --check src spec`, `./bin/ameba src spec` (built once from
`lib/ameba/src/cli.cr`), `crystal spec` and `shards build`, after `shards
install`. The only runtime dependency is `kiwi`, a Cassowary solver the
vendored TUI toolkit uses for layout.

## The harness

The toolchain image is `crystallang/crystal:1.21.0-alpine`, the same one CI
and the release build use. The source tree is mounted read-only; installed
shards and the compiler cache live in a Docker volume named after the
checkout's path, so a second run takes seconds and two git worktrees never
share mutable state. Build output goes to `.dev/`, which is ignored.

### End-to-end scenarios

The specs prove the argv Fluxion builds. `./dev e2e` proves what that argv
does: each scenario under `e2e/scenarios/` applies a real profile, as an
ordinary user with passwordless `sudo`, against a real pacman, in a fresh
`cachyos/cachyos` container (`--os arch` for `archlinux`). A scenario can ask
for the other kind of machine instead — sudo that wants a password, and a
terminal to type it on (`SUDO=password`, `APPLY_TTY=1`, `/e2e/lib/pty-run`);
`e2e/README.md` describes both.

For every scenario the runner:

1. runs `validate`;
2. runs `dry-run` and proves it changed nothing — installed packages,
   pacman's transaction log, every file under `/etc`, `/usr/local`, `/opt`
   and `$HOME` (mode, owner, mtime and sha256), and Fluxion's state
   directory are snapshotted before and after;
3. runs `apply`, then the scenario's `assert.sh`;
4. runs `apply` again and proves that nothing executed and the host did not
   change;
5. runs `status` and `diff` and requires them to report no drift.

```bash
./dev e2e                      # all of them, 4 at a time
./dev e2e -j 8 pacman-packages file-writes
./dev e2e --os arch            # on archlinux:latest instead of cachyos/cachyos
./dev e2e --keep commands      # keep a failed scenario's container
./dev e2e-shell --systemd      # poke around in a fresh container
```

A scenario that sets `HEAVY=1` downloads gigabytes and is left out of a plain
`./dev e2e`; it runs when it is named. There are two:
`cachyos-workstation-apply` and `example-arch-apply`.
[`quality.md`](quality.md) lists what the scenarios prove, area by area, and
what nothing proves.

Logs for every stage land in `.dev/e2e/latest/<scenario>/`; start with
`runner.log`.

A scenario is a directory holding a `profile.yaml` and, optionally, an
`assert.sh`, a `setup.sh` and a `scenario.conf`. A scenario can expect a
failure (an exit code and output patterns), ask for a container booted with
systemd as PID 1 (`MODE=systemd`), or record that it currently fails because
of a bug in Fluxion (`KNOWN_BUGS`, reported as XFAIL until the bug is fixed
and as a failing XPASS once it is). [`e2e/README.md`](../e2e/README.md) is the
reference for all of it.

**`fluxion apply` is never run on the host** — by the harness, by CI, or by
hand while developing. Use `./dev e2e` or `./dev e2e-shell`. Everything the
harness creates in Docker is labelled `fluxion-e2e=1`; `./dev clean` removes
only this checkout's share of it, `./dev clean --all` the shared caches too.

## Trying it

```bash
./dev fluxion validate -c examples/example-fedora.yaml
./dev fluxion dry-run  -c examples/example-arch.yaml
./dev fluxion status   -c examples/cachyos-workstation/
```

`./dev fluxion` runs the binary that `./dev build` made in a throwaway
CachyOS container, with the repository mounted read-only at `/repo`.

`validate`, `plan`, `dry-run`, `status`, `diff` and `doctor` change nothing —
every scenario proves that of its dry run by snapshotting the machine before
and after — but while working on Fluxion they go through a container like
everything else: the binary under test is the one that may be wrong.

`dry-run` (and `apply --probe-only`, which is the same thing) runs every probe
and reports what an apply would still have to do, without doing it.

## How the tests are written

`Executor::FakeShellRunner` records the argv a step executor builds and replays
canned results:

```crystal
runner = Fluxion::Executor::FakeShellRunner.new.on("install -y broken", 1)
summary, _, _ = run(profile, runner)

summary.succeeded.should eq(2)
runner.ran?("install -y curl").should be_true
```

A step executor's real contract is the argv it builds and how it reads a
result, and both are observable here. That is what lets the suite pass on a
machine with no `dnf`, no `flatpak`, and no network.

`ProfileHelpers` writes a profile to a temporary directory and parses it, so a
spec states the YAML it means rather than referring to a fixture file:

```crystal
result = ProfileHelpers.parse(<<-YAML)
  apiVersion: fluxion.dev/v1alpha1
  kind: WorkstationProfile
  metadata:
    name: p
  spec:
    target:
      os:
        distribution: fedora
    phases:
      - name: base
        steps:
          - name: tools
            kind: dnf-packages
            spec:
              packages: [git]
  YAML

result.errors.should be_empty
```

The shipped example profiles are the parser's end-to-end check:
`spec/config/examples_spec.cr` parses every one of them, so a regression in
any parser surfaces there first. What the commands do once they run is the
business of the scenarios under `e2e/`.

`examples/cachyos-workstation/` is the acceptance test of the whole product:
a real workstation's bootstrap. The suite dry-runs it on every run
(`cachyos-workstation-dry-run`) and `./dev e2e cachyos-workstation-apply`
applies all of it in a systemd container. A change that makes either fail
has broken something a user would meet on the first day.

## Adding a step kind

Seven places, in order:

1. **`core/steps/`** — the validated data. No IO.
2. **`config/step_parser/`** — YAML in, that type out.
3. **`config/schema.cr`** — the fields the kind's `spec` accepts, in
   `Schema::STEP_SPECS`. Validation rejects every key that is not declared
   there, so a parser that reads a key the schema does not list has added a
   field nobody can use: every profile that sets it fails with "unknown
   field". The same goes for a new field on an existing kind.
4. **`config/plan_kinds.cr`** — the kind id, its category, and its entry in
   `STEP_TYPES`. `fluxion kinds`, `validate`, the did-you-mean suggester, and
   the mapper all read that one table, so they cannot drift apart.
5. **`core/item_type.cr`** and **`executor/item_types.cr`** — the `ItemType`
   member and the arm that maps the step onto it. This is the discriminator
   written to the state file and the key probes dispatch on, so getting it
   wrong misreports the item rather than failing.
6. **`executor/step_executor.cr`** or **`executor/executors/`** — the commands.
   Register it in `ExecutorRegistry.default`.
7. **`executor/probe.cr`** — how to tell whether it is already there, if it has
   an observable footprint. Register it in `ProbeRegistry.default`.

Then document it in `docs/config-schema.md`, in the same order the table
declares it.

Steps 4 and 5 are the ones that used to fail silently — a kind missing from
`STEP_TYPES` vanished from the profile while `validate` still reported success,
and a kind missing from the `ItemType` table recorded its items under the wrong
discriminator. Both now fail loudly, and `spec/config/kind_tables_spec.cr`
checks the tables against each other and against every `Step` subclass.
`spec/config/schema_spec.cr` holds `STEP_SPECS` to the kind table, and
`spec/config/docs_examples_spec.cr` runs every YAML example in
`docs/config-schema.md` through the parser, so the reference and the schema
cannot quietly disagree.

### How a profile is read

Three stages, each in its own file, all before anything is validated:

1. `Config::Sources` reads what `-c` named — files, directories, several
   `---` documents — through `Config::Document`, a YAML parser that keeps
   scalars and keys as written (`0644`, `1.20`, `off`, `+3`), rejects
   duplicate keys, and notes the line and column of every key and list
   element by its path.
2. `Config::Composer` turns those documents into one. `Config::Sugar` expands
   the shorthand of each (`spec.steps`, a kind as a key, unnamed steps), and
   `Config::Overlay` merges every `ProfileOverlay` the host selects into the
   one `WorkstationProfile`, by name. `Config::Origins` remembers which
   document each piece came from, so a diagnostic raised against the merged
   document is reported at the path its author wrote, with the line it is
   on. A parser never deals in lines: it reports a path, and `Origins`
   places it.
3. `Config::Manifest` parses the result, which is an ordinary long-form
   profile. `fluxion render` prints exactly this document.

A profile that is one plain file passes through the first two stages
untouched, and everything from here on never sees shorthand or an overlay —
which is why neither can drift from the long form.

`Config::Interpolator` substitutes `${...}` over the merged tree.
`Manifest` then holds the whole document to `Schema::PROFILE` through
`Context#expect_fields` — unknown keys and wrongly shaped values are reported
there, once, for every level — and only after that do the parsers read the
fields they know. A `when` block and a step's `spec` are checked where they
are parsed (`ConditionParser`, `Manifest`), because their fields depend on
context.

The tables and the parsers are held to each other by
`spec/config/schema_reads_spec.cr`: it loads every shipped example and every
example in the schema reference with `Config::ReadAudit` switched on, and
fails when a parser looks up a key its mapping's table does not declare, or
when a declared key is never looked up — a field that would validate and do
nothing. A new field therefore needs an example that uses it, in
`docs/config-schema.md` or in that spec.

`Schema` is plain data: a `Fields` per mapping, each key with a `Shape` and,
where it nests, the `Fields` below it. `Config::JsonSchema` generates the
editor schema from it (`fluxion schema`), and `spec/config/json_schema_spec.cr`
fails when the committed copy under `schema/` no longer matches. After
changing a field table, regenerate it:

```bash
./dev build && ./dev fluxion schema > schema/fluxion.v1alpha1.schema.json
```

A field that only exists in a written file — `spec.steps`, `spec.include`, an
overlay's `spec.when` — is declared in the "what a profile may be written as"
tables at the end of the envelope section, which the JSON Schema reads and the
parser never sees.

## Adding a command

One file under `cli/commands/`, subclassing `Command`, plus a line in
`App#commands`. Each command owns its own option parsing, so `fluxion plan
--help` describes plan rather than a merged surface.

Write to `@output` and `@error_output` rather than `STDOUT`/`STDERR` — the
specs assert on rendered output without spawning the binary.

## Conventions

**Comments say why, not what.** The code already says what it does. A comment
earns its place by explaining a decision that is not obvious from reading it —
usually a trade-off, a failure mode, or a rule that exists because the
alternative is worse.

**Errors accumulate where a human is reading them.** Config parsing collects
diagnostics rather than raising at the first problem, because a profile with
five typos should take one run to fix.

**Refuse rather than guess.** An unverifiable download, an ambiguous archive
member, a `state forget` matching several entries — each of these is refused
with an explanation. Picking one is a guess, and a guess about what to install
as root is the wrong kind of convenience.

**Commit gradually,** with [Conventional Commits](https://www.conventionalcommits.org)
messages, one self-contained change at a time.

## The port reference

`.port-spec/` holds four documents extracted from the Java implementation: the
core domain model, the config parser and TUI, the CLI surface, and the
executor. They pin exact enum spellings, argv vectors, validation messages, and
the state file format.

They are where this implementation started, not where it is: `apply`
converges by default, profiles are parsed strictly and sudo is asked for once,
none of which the Java version did. `.port-spec/STATUS.md` lists the
divergences that were deliberate. What Fluxion does today is described in
`docs/`, changes since the last release in `CHANGELOG.md`, and what is proven
in [`quality.md`](quality.md).

## Moving a delegated tool to a new release

`KnownTools` in `src/fluxion/executor/executors/tools.cr` pins one release of
`dotbot-go`, `nerd-fonts-installer` and `binstaller`, with the SHA-256 of each
platform's release asset. Nothing refreshes those by itself, on purpose: the
digests are the trust anchor, so a new one is a reviewed change.

1. Download the new release's assets for `linux-amd64` and `linux-arm64` and
   take their `sha256sum`. Compare with the `.sha256` the release publishes,
   and read the release notes for changed flags or output.
2. Update the version constant on the step class
   (`DotbotStep::DEFAULT_INSTALLER_VERSION` and its siblings in
   `src/fluxion/core/steps/binaries.cr`) and the asset names and digests in
   `KnownTools`.
3. Run the scenarios that use the real tools:

   ```bash
   ./dev e2e tools-resolution-order tools-binstaller-profile tools-nerd-fonts \
             tools-dotfiles-overlay tools-full-list-dry-run
   ```

   `tools-resolution-order` installs all three from the live release, so a
   wrong digest fails there. The others fail if a flag was renamed, or if the
   plan output the probes read (`executor/probes/delegated.cr`) changed shape
   — in which case `status` reports `unknown … printed a plan Fluxion could
   not read`, and the patterns in that file need the new wording.

A user who needs a newer tool before Fluxion pins it can put it on `PATH`;
that copy wins.

## Releasing

Tag a version and push it. The release workflow builds a static Linux binary
and publishes it with a SHA-256 checksum file and a copy of the install script.

```bash
git tag -a v0.5.0 -m "v0.5.0"
git push origin v0.5.0
```

Update `version:` in `shard.yml` first — `fluxion --version` reads it at
compile time — and give the `Unreleased` section of `CHANGELOG.md` the
version and the date. Run `./dev all`, `./dev e2e --os arch` and the two
`HEAVY` scenarios by name on the commit that will carry the tag.

## Publishing the site and the wiki

Both live in this repository so a change to behaviour and the page describing
it land in the same commit. Each is published to somewhere GitHub serves from.

**The site** is `site/` — a self-contained `index.html` with no external
fonts, scripts, or stylesheets. GitHub Pages serves the `gh-pages` branch, and
`.github/workflows/pages.yml` rewrites that branch on any push to `main` that
touches `site/`. The branch is a single orphan commit each time: the site is
build output, not history.

Nothing needs doing by hand. To publish out of band — testing a change, or
after editing the workflow itself:

```bash
./scripts/publish-site.sh --dry-run   # what would go live
./scripts/publish-site.sh             # push gh-pages yourself
gh workflow run Pages                 # or let Actions do it
```

Preview locally first; it is a static page, so anything serving a directory
will do:

```bash
python3 -m http.server -d site 8000
```

**The wiki** is `wiki/`, published to the separate `fluxion.cr.wiki.git`
repository:

```bash
./scripts/sync-wiki.sh --dry-run
./scripts/sync-wiki.sh
```

This one is manual. A wiki repository only materialises once its first page has
been created through the web UI, and there is no API for that step, so the
script checks and says what to do rather than failing obscurely.

`wiki/README.md` documents the source and is deliberately not published.
