# Config schema reference

A Fluxion profile is a `WorkstationProfile` manifest: a YAML document with an
`apiVersion`/`kind` header and a list of phases. Save it as
`~/.config/fluxion/default.yaml`, which is what every command reads when `-c`
is not given, or pass any other path with `-c`. A profile can also be spread
over several files and patched per machine — see
[Composition](#composition-several-files-one-profile) — and written far more
briefly than the long form shown here — see [Shorthand](#shorthand).

```yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: developer-workstation
spec:
  target:
    os:
      distribution: fedora
      release: "44"
  phases:
    - name: core
      steps:
        - name: core-cli
          kind: dnf-packages
          spec:
            packages: [git, curl, ripgrep]
```

`apiVersion` is `fluxion.dev/v1alpha1`. `initkit.io/v1alpha1`, the name the
schema was born under, is accepted as well and means exactly the same;
existing profiles do not need to change.

For completion and validation in an editor, see
[Editor support](#editor-support).

---

## Top-level fields

| Field | Required | Description |
|---|---:|---|
| `apiVersion` | yes | `fluxion.dev/v1alpha1`, or the older `initkit.io/v1alpha1`. |
| `kind` | yes | `WorkstationProfile`. (`ProfileOverlay` documents patch one; see [Composition](#composition-several-files-one-profile).) |
| `metadata.name` | yes | Profile identity. State is kept per name (`~/.local/share/fluxion/<name>.state.json`), so two profiles on one machine need two names. Must not be blank or contain spaces. |
| `metadata.labels` | no | Free-form string map. Accepted for your own bookkeeping; Fluxion does not read it. |
| `spec.target` | no | Declared target OS. Inferred from the host when left out. |
| `spec.policy` | no | Profile-level execution defaults. |
| `spec.vars` | no | String variables available to `${...}` interpolation. |
| `spec.sources` | no | Repository and Flatpak remote declarations, set up just before the first step that needs them. |
| `spec.phases` | yes¹ | The phase DAG. At least one phase, each with at least one step. |
| `spec.steps` | no | Shorthand for a phase named `default`; see [Shorthand](#shorthand). |
| `spec.include` | no | Overlay files to merge in; see [Composition](#composition-several-files-one-profile). |

¹ unless `spec.steps` is given.

The header is the only version signal, and it is checked before anything else. A
document that is empty, is not a mapping, or carries neither `apiVersion` nor
`kind` is refused with a single message naming the header it expected: it is not
a profile at all, and every field-level complaint after that would be noise.

A file is also refused if it is larger than 8 MiB or is not a regular file. A
file may hold several documents separated by `---`; every one of them is read,
and each must be a `WorkstationProfile` or a `ProfileOverlay`.

A profile may be a symlink, which is how dotfile managers put one in place.
The link is followed, and relative paths in the profile (`script:`, `source:`,
`workingDir:`, a delegated `config:`) resolve against the directory holding the
real file, not the directory holding the link. `${profile.dir}` names that
directory.

### Strictness

Fluxion reads a profile the way `kubectl` reads a manifest: anything it does
not understand is an error, never something it skips over.

- **Unknown fields are errors**, at every level — the top level, `metadata`,
  `spec`, a phase, a step, a step's `spec`, an item inside it, a `when` block.
  The diagnostic names the exact path, the line and column of the file it is
  written at and, when the key is close to a real one, the spelling that was
  probably meant:

  ```text
  error spec.phases[1].dependson: unknown field 'dependson'
          at line 24, column 7
          did you mean 'dependsOn'?
  ```

  A misspelt key is the mistake that changes what runs without failing: a
  typo'd `dependsOn` drops the ordering, a typo'd `when` runs the step on
  every host.
- **A key may appear once per mapping.** Two `spec:` blocks under one step are
  a YAML parse error naming the line, not "the last one wins".
- **Values must have the right type.** `sudo: ture`, `timeoutSeconds: abc`,
  `dependsOn: {core: true}` and a `spec` that is a string are errors; none of
  them falls back to the field's default.
- **Scalars mean what was written.** A profile has no floating-point, octal or
  date fields, so `version: 1.20` is the string `1.20` (not the number `1.2`),
  `mode: 0644` is the mode `0644` (not YAML's octal `420`), and
  `release: 2024-01-01` is a label. Quoting them is allowed and changes
  nothing. The same goes for the words YAML 1.1 reads as booleans and for
  numbers written with a sign or an underscore: in `argv: [nmcli, radio, wifi,
  off]` the last word is `off`, `[tail, -n, +3]` passes `+3`, and a step may be
  named `on`. A flag field — `sudo`, `enabled`, `optional` — still reads
  `true`/`false`, `yes`/`no`, `on`/`off` and `y`/`n`, in any case; nowhere
  else is one of those words a boolean.
- **A key is the text that was written.** `env: {ON: "1"}` sets a variable
  called `ON`, and `NO`, `1` and `~` are names like any other. A key that is
  not a single name (`? [a, b]`) is an error.
- **A null is not a word.** An unquoted `~` or `null` among the words of a
  command (`argv: [ls, -la, ~]`) is an error, not an argument that is left
  out. Quote it: `"~"`.
- **A field is accepted only where it is read.** Where two spellings of one
  thing exist and only one can apply — `args` beside `argv`, two of `run`,
  `argv`, `command` and `shellCommand` on one item, an item's options on a
  `shell-scripts` spec that lists `scripts` — the one that would be ignored is
  an error.

The accepted fields are declared once, in `src/fluxion/config/schema.cr`; the
tables in this document describe the same set, and so does the JSON Schema
`fluxion schema` prints.

---

## Composition: several files, one profile

One machine's setup rarely fits one file comfortably, and two machines rarely
want exactly the same one. Fluxion's model for both is deliberately small:

- there is exactly **one `WorkstationProfile`** — the base;
- any number of **`ProfileOverlay`** documents are merged into it **by name**;
- an overlay may carry a `when`, and is left out on machines it does not match.

The result is one ordinary profile. `fluxion render` prints it, and everything
else — `validate`, `plan`, `apply`, state — works on that one profile, named by
the base's `metadata.name`.

### Where documents come from

| Given | Read |
|---|---|
| `-c file.yaml` | Every `---` document in the file. |
| `-c directory/` | Every `*.yaml` and `*.yml` file directly in it, in name order. Subdirectories and dot-files are not read. |
| `-c a -c b` | Both, in the order given. `-c` may be repeated. |
| `spec.include` in the profile | The files it lists. |

Every YAML file in a directory given to `-c` must be a Fluxion document; a
file that is something else is an error, not something skipped. Keep scripts
and other tools' configuration in a subdirectory. A file reached twice — listed
in `spec.include` and also sitting in the directory — is read once, and
applied where the include lists it: included overlays come first, in the
order written, then the rest of the directory in name order.

```yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: workstation
spec:
  include:
    - ./common.yaml                            # must exist
    - path: ./hosts/${host.hostname}.yaml      # only on machines that have one
      optional: true
  phases:
    - name: packages
      steps:
        - name: cli
          kind: pacman-packages
          spec:
            packages: [git, zsh]
```

`spec.include` entries are paths relative to the profile's file, each a string
or an object with `path` and `optional`. A path may use the built-in variables
and the environment — `${host.hostname}`, `${host.os.id}`, `${env.ROLE}` — but
not `spec.vars`, which overlays are themselves allowed to set. A missing file
is an error unless the entry says `optional: true`, in which case it is listed
among the skipped entries. A variable that does not resolve is always an
error: "this machine has no host file" and "the path could not be worked out"
are different things. Only the `WorkstationProfile` may include, and what it
includes must be overlays.

### `ProfileOverlay`

```yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: workstation
spec:
  vars:
    editor: vim
  phases:
    - name: packages
      steps:
        - name: cli
          kind: pacman-packages
          spec:
            packages: [git, zsh]
        - name: games
          kind: pacman-packages
          spec:
            packages: [steam]
---
apiVersion: fluxion.dev/v1alpha1
kind: ProfileOverlay
metadata:
  name: laptop                 # required, unique among overlays
spec:
  when:                        # optional: merge only on matching machines
    chassis: laptop
  vars:
    editor: nvim               # replaces the profile's value
  phases:
    - name: packages           # a phase the profile has: patched
      steps:
        - name: cli            # a step the phase has: patched
          spec:
            packages: [powertop]     # lists append: git, zsh, powertop
        - name: games
          enabled: false       # switched off on this machine
        - name: power          # a step the phase does not have: added
          kind: pacman-packages
          spec:
            packages: [tlp]
    - name: services           # a phase the profile does not have: added
      dependsOn: [packages]
      steps:
        - name: tlp
          kind: systemd-unit
          spec:
            units: [tlp.service]
```

An overlay's `spec` takes the fields a profile's does (except `include`), plus
`when`. It is merged into the profile's `spec` by one rule:

| In the overlay | Effect |
|---|---|
| an object | merged key by key |
| a list | **appended** to the profile's list |
| a scalar | replaces the profile's value |
| `null` | removes the key |
| an entry of `phases`, or of a phase's `steps` | matched by `name`: an existing name is patched by the rows above, a new name is added at the end |

So an overlay adds packages by naming the step and listing only the new ones,
overrides a variable by setting it, and turns a step or a phase off with
`enabled: false`. There is no way to delete one element of a list; a step
whose list a machine needs shorter is switched off there and declared again
under another name.

Overlays are applied in order: those from `spec.include`, as listed, then the
rest in the order `-c` supplied them (name order within a directory). Later
overlays see what earlier ones did.

A step being patched need not repeat its `kind`; if it does, it must be the
same one. A step with no `kind` is always a patch, so naming a step the phase
does not have is an error rather than a new step with a missing kind:

```text
error laptop.yaml: spec.phases[0].steps[0]: patches step 'clu', which phase 'packages' does not declare
        did you mean 'cli'?
```

### `when` on an overlay

`spec.when` takes the same matchers as a step's `when` — `distribution`,
`hostname`, `gpu`, `chassis`, `virtualization`, `architecture`, `env` and the
rest of [Conditions](#conditions). An overlay that does not match is not
merged and appears among the skipped entries with the reason:

```text
Skipped entries:
  ○ laptop                       when.chassis is desktop, needs laptop
```

It is still validated: Fluxion merges it into a scratch copy of the profile and
reports what that breaks, so a mistake in the laptop overlay is found on the
desktop where it was written. The scratch copy is tried twice, with the
overlays that carry no `when` and with every overlay, and only what breaks
both ways is reported — so two overlays for different machines that could
never be merged together (`gpu-amd.yaml` and `gpu-nvidia.yaml`, each adding
its own driver step) do not fail each other, and an overlay may patch a step
that another guarded overlay adds.

An overlay is selected when the profile is loaded, before any step has run, so
its `when` may not use `commands` / `commandExists` — a tool installed by the
run itself could never be seen. Guard the steps themselves for that.

The declared `spec.target` is checked against the merged profile. A profile
whose overlays add other distributions' package steps either leaves
`spec.target` out, or guards those steps themselves.

### What is refused

Composition is only useful if it is predictable, so anything that could be
read two ways is an error naming both sides:

- more than one `WorkstationProfile`, or overlays with no profile to patch;
- two overlays with the same `metadata.name`;
- a YAML file in the directory that is neither kind;
- a step declared in two documents under the same name with a `kind` in both
  — which is "two steps with one name", reported with the file that declared
  it first;
- an overlay changing a step's `kind`;
- an unnamed step in an overlay whose generated name (see
  [Shorthand](#shorthand)) lands on an existing step. Write the name out to
  extend that step, or choose another to add one.

When a profile is composed from more than one document, every diagnostic is
prefixed with the document it came from — the file, and `#2` for the second
document in it — followed by the path as written in that document, and its
line is a line of that file.

### Paths and names

Relative paths (`script:`, `source:`, a delegated `config:`) resolve against
the directory of the file holding the `WorkstationProfile`, whichever document
they are written in, and `${profile.dir}` is that directory. State is recorded
under the profile's `metadata.name`; overlay names appear only in diagnostics
and skip reasons.

### Seeing the result

```bash
fluxion render -c ~/.config/fluxion/         # the merged, expanded profile
fluxion plan   -c ~/.config/fluxion/         # what it would do here
```

`render` prints one `WorkstationProfile` in the long form, with a comment
listing every document read, which overlays were skipped and why, and which
document each step came from. Its output is a valid profile: redirect it to a
file and `-c` that file to get the same plan. Variables are left as written.

`examples/composed/` is a working directory profile: a base, an overlay per
distribution and chassis, and a per-host include.
`examples/cachyos-workstation/` is a complete workstation: a profile that
includes its parts in order, an overlay for containers, and a host file.

---

## Shorthand

The long form — `phases`, then `steps`, each with `name`, `kind` and `spec` —
is what Fluxion parses and what every table in this document describes. A
profile may be written more briefly; the short forms are expanded when the
file is read and mean exactly the same.

```yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: cachy
spec:
  steps:
    - pacman-packages: [git, zsh, fzf]
    - flatpak-packages: [org.telegram.desktop]
    - systemd-unit: [docker.service]
    - user-groups: [docker]
    - name: clock
      when: {chassis: laptop}
      system-setting:
        timezone: Europe/Kyiv
```

| Short form | Stands for |
|---|---|
| no `spec.target` | the distribution of the machine the profile is applied on |
| `spec.steps: [...]` | a phase named `default` holding those steps, placed before `spec.phases` |
| `- <kind>: [a, b]` | `kind: <kind>` with the list as the kind's list field |
| `- <kind>: a` | the same, a list of one |
| `- <kind>: {...}` | `kind: <kind>` with the object as its `spec` |
| `- <kind>:` | `kind: <kind>` with no `spec` (the Control kinds) |
| a step with no `name` | `name: <phase>-<kind>` |

The list field of each kind that has one:

| Kind | Field |
|---|---|
| `apt-packages`, `aur-packages`, `cargo-packages`, `dnf-packages`, `pacman-packages`, `zypper-packages`, `sdkman-packages` | `packages` |
| `flatpak-packages` | `apps` |
| `commands` | `commands` |
| `shell-scripts` | `scripts` |
| `file-writes` | `files` |
| `systemd-unit` | `units` |
| `user-groups` | `groups` |
| `git-repo` | `repos` |
| `gpg-key` | `keys` |

Every other kind takes an object: `- system-setting: {timezone: Europe/Kyiv}`.
The step's own fields — `name`, `description`, `when`, `enabled`, `execution` —
sit beside the kind key as they would beside `kind`.

A few rules keep the short form from being a second schema:

- A step uses either the kind key or `kind` and `spec`, never both, and names
  one kind.
- An unnamed step is called `<phase>-<kind>`: the first example's steps are
  `default-pacman-packages`, `default-flatpak-packages` and so on. That name
  is what `plan`, `status` and `state forget` show and take. Two unnamed steps
  of the same kind in one phase are an error — a numbered name would change
  when a step was inserted above it — so name at least one of them.
- A profile that uses `spec.steps` may also have `spec.phases`, which may
  `dependsOn: [default]`, but may not declare a phase called `default` itself.
- `spec.target`, when present, is still enforced: a `pacman-packages` step in
  a profile that declares `fedora` is an error.

Nothing is hidden: `fluxion plan` lists every step under its generated name,
and `fluxion render` prints the profile in the long form. Diagnostics name the
place in the file that was written (`spec.steps[2]`), with the field inside a
step in its long-form position (`spec.steps[2].spec.packages[0]`).

---

## `spec.target`

```yaml
spec:
  target:
    os:
      distribution: debian     # required when `target` is given
      codename: bookworm       # debian/ubuntu: preferred over release
      release: "12"            # optional; `version` is accepted as an alias
```

Supported distributions are `fedora`, `arch`, `opensuse`, `debian`, and
`ubuntu`. Common derivatives resolve to their base — CachyOS, EndeavourOS,
Manjaro, and Garuda are `arch`; Pop!\_OS and Linux Mint are `ubuntu` — because
that is the right answer for every decision Fluxion makes from the value.

`spec.target` may be left out altogether. The profile is then for whichever
machine it is applied on: the target is that machine's distribution, and the
package-manager check below is made against it. Declare a target when the
profile is meant for one distribution and should say so when applied on
another.

The target is a declaration, not a selector. It is mapped into the core model so
validation, state, and reports have something to name, and it is what
`validate` checks package managers against, but it does not decide which steps
run. That is settled by host facts and `when` rules.

`spec.target.os` takes `distribution`, `codename` and `release` (or `version`)
and nothing else. To restrict work to an architecture or an OS family, use a
`when` rule.

The target is compared with the machine in one way. A step that is selected on
this host and installs with a distribution package manager the host does not
have — a `dnf-packages` step on Arch — will fail when it runs, so:

- `fluxion validate` reports it as a warning (the profile itself is valid; it
  is the machine that is the wrong one);
- `fluxion doctor` reports `target os` as a failing check;
- `fluxion apply` refuses to start and names the steps. Guard them with
  `when: {distribution: ...}`, or pass `--allow-foreign-steps` to run them
  anyway.

A profile that targets one distribution and guards everything meant for
another runs anywhere without complaint.

Debian and Ubuntu identify releases by codename, so `codename` is read first
there; everywhere else `release` (or `version`) is the useful label.

---

## `spec.policy`

```yaml
spec:
  policy:
    dryRun: false
    continueOnError: true
    requireSudo: true
```

| Field | Description |
|---|---|
| `dryRun` | Config-level dry-run default. The CLI dry-run modes still force non-mutating execution regardless. |
| `continueOnError` | Default for steps that set neither `execution.continueOnError` nor `spec.continueOnError`. |
| `requireSudo` | Unset, Fluxion decides from the selected steps whether the run needs root, and gets a sudo session up front when it does. `true` asks for one even when no step visibly needs root; `false` never asks, and leaves each `sudo -n` to your sudoers rules. Dry runs never authenticate. See [privileges.md](privileges.md). |
| `statePath` | Read by the Java implementation and ignored here, with a warning: state is kept per profile name under `~/.local/share/fluxion`, and `fluxion state path` prints the file. Remove it from a migrated profile. |

---

## `spec.vars`

```yaml
spec:
  vars:
    binDir: ${HOME}/.local/bin
    configDir: ${HOME}/.config/fluxion
```

`${name}` tokens are interpolated across every string in the document before
validation and mapping. `spec.vars` values must be strings and may reference
each other. A name resolves to the first of:

1. A `spec.vars` entry. The profile's own declarations always win, so a
   variable named `EDITOR` or `SHELL` means the same thing in a terminal, over
   SSH and in a container.
2. A built-in variable, from the table below.
3. `env.NAME` — the environment variable `NAME`, stated explicitly.
4. A bare `NAME` from the environment, which is how `${NPM_TOKEN}` works.

| Built-in | Value |
|---|---|
| `HOME`, `host.home` | The home directory Fluxion acts on. |
| `USER`, `host.user` | The account Fluxion acts on. Taken from the passwd entry when `USER` and `LOGNAME` are unset (`docker exec`, systemd, cron), so it is never empty. |
| `profile.dir` | The directory holding the profile file, after following a symlink. |
| `profile.name` | `metadata.name`. |
| `host.hostname` | The short host name. |
| `host.os.id`, `host.os.name` | The host's own `/etc/os-release` ID: `cachyos` on CachyOS. |
| `host.os.distribution` | The base distribution it maps to: `arch` on CachyOS. |
| `host.os.family` | `arch`, `debian`, `fedora` or `suse`. |
| `host.os.arch` | `amd64` or `arm64`. |

A cycle or a name nothing defines is a validation error carrying the field
path — and, inside a step, the step's name — with the nearest defined variable
as a suggestion. A built-in that could not be determined on this host is
undefined, not empty.

**Writing a literal `${...}`.** `$${name}` renders as `${name}` and is never
looked up. Use it wherever the text is meant for something else to expand
later — a dotfile written by `file-writes`, a systemd unit, a `.desktop` file:

```yaml
content: |
  export PATH="$${HOME}/.local/bin:$${PATH}"
  export EDITOR="$${EDITOR:-vim}"
```

Without the escape the first line would be written with the `HOME` and `PATH`
of the bootstrap run, and the second would be an "unresolved variable" error.
The escape exists only where Fluxion substitutes. In the shell fields listed
next nothing is substituted, so nothing is unescaped either: `$${x}` there
reaches the shell as `$${x}`.

**Shell syntax is left to the shell.** Only braced `${name}` is interpreted;
`$(...)`, backticks, globs and unbraced `$VAR` stay literal everywhere. And in
a field whose contents are handed to a shell, Fluxion substitutes nothing at
all: `${HOME}`, `${1:-default}`, `${files[@]}` and `${name%.txt}` reach the
shell exactly as written. Those fields are a `commands` string item, `run` and
`shellCommand`, `unless`, `probeCommand`, an `assert` step's `command`, and an
inline `shell-scripts` `content` body.

The one thing refused there is a name only Fluxion could resolve — a
`spec.vars` entry, or `host.*`, `profile.*`, `env.*` — because the shell would
expand it to nothing and the command would run with a hole in it. Context-free
substitution into shell text cannot be made safe, so pass the value as data
instead: through `env`, or as an element of `argv`/`args`, both of which
interpolate.

```yaml
vars:
  binDir: ${HOME}/.local/bin
# ...
commands:
  - name: list-bin
    env:
      BIN_DIR: ${binDir}          # interpolated: env values are data
    run: 'ls "${BIN_DIR}"'        # left for the shell
```

---

## `spec.phases`

A phase groups steps that belong together and carries the ordering, restart, and
failure policy for that group.

```yaml
spec:
  phases:
    - name: shell-foundation        # required, unique across the profile
      description: "Login shell and its plugins"
      dependsOn: [system-foundation] # optional, defaults to []
      enabled: true                  # false leaves the whole phase out
      when:                          # optional; same grammar as a step's `when`
        distribution: fedora
      restartPolicy:
        type: prompt-logout
        message: "Log out and back in, then re-run fluxion."
      execution:
        continueOnError: true        # default: true
      steps:
        - name: shell-tools
          kind: dnf-packages
          spec:
            packages: [zsh]
```

| Field | Required | Description |
|---|---:|---|
| `name` | yes | Unique across the profile. It is what `plan`, `explain`, and `state` print. |
| `description` | no | One line, shown in plans and reports. |
| `dependsOn` | no | Phases that must complete first. Targets must exist and must not form a cycle. |
| `enabled` | no | `false` skips every step of the phase, each reported as `phase <name> disabled (enabled: false)`. |
| `when` | no | Host condition for the whole phase. |
| `restartPolicy` | no | What has to happen before later work is meaningful. |
| `execution.continueOnError` | no | Default `true`. |
| `steps` | yes | At least one step. |

Phases run in the order they are declared, except that a phase waits for
every phase it `dependsOn`: at each turn the first declared phase whose
dependencies have run is the next one. A phase with no `dependsOn` therefore
stays where it was written — a closing phase declared last runs last — and
`dependsOn` is what to declare when the order is a requirement rather than a
habit, because it is also what blocks a phase when the one before it failed.
`plan` prints the order, and `--from-phase NAME` means "NAME and everything
after it in that order".

What a failure stops depends on what failed:

- An item of a step with `continueOnError: true` — the default for package
  lists and `commands` — is tolerated: the step, the phase and the phases that
  depend on it carry on.
- A step with `continueOnError: false` is required. When one of its items
  fails the step stops, the phase is failed, and every phase that depends on
  it — directly or through another — is blocked. The failed phase's remaining
  steps still run.
- A phase with `execution.continueOnError: false` ends at its first failed
  item of either sort, failed, and blocks its dependents.

Every failure is reported and makes `apply` exit 5, tolerated or not.

A phase whose `when` names a host fact this machine does not match
(`distribution`, `osFamily`, `architecture`, …) contributes no steps, but each
of its steps is still reported as skipped with `phase <name> when.<reason>`. A
step that vanished from `plan` entirely would look like it was never in the
profile.

The `commands` and `commandExists` parts of a `when` — on a phase or on a
step — are asked when the run reaches that phase or step, not when the profile
is loaded. A phase guarded on `commandExists: flatpak` therefore runs in the
same `apply` as the earlier phase that installs flatpak; if the tool is still
missing when the run gets there, its items are reported as skipped with the
reason and nothing that depends on the phase is blocked.

### `restartPolicy`

```yaml
restartPolicy:
  type: none
```

```yaml
restartPolicy:
  type: prompt-logout
  message: "Log out and back in, then re-run fluxion."
```

```yaml
restartPolicy:
  type: requires-new-shell
  shell: zsh                      # zsh | bash | sh
```

`prompt-logout` records completed state, emits a restart-required event, and
stops so the user can log out and resume deterministically. `apply` then exits
75, the checkpoint code, so a wrapper running several profiles knows to stop,
and prints the command to run after logging back in. That next `apply` finds
every item of the phase already done, so the phase has nothing to ask a logout
for and the run carries on to the phases after it. A dry run says where the
apply would stop for the logout and goes on to preview the phases after it.
`requires-new-shell` is recorded and shown by `plan`; it does not change how
later steps run. It is not needed for the usual reason people reach for it:
what an installer puts in a per-user directory is visible to the steps after
it in the same run without any restart — see
[What later steps can see](#what-later-steps-can-see).

A phase that ran nothing never carries its restart policy: it has nothing for
the user to log out of. That covers a phase whose `when` is unmet, and also
one whose every item was skipped (by a probe, or from state for an item with
no probe) or that only re-checked asserts. Such a phase is recorded as completed and the run
carries on to the next one. A malformed policy is still reported.

A `prompt-logout` phase that changed the host and then failed or was stopped
before its end still owes that logout. The state file remembers it
(`pendingLogout`), so the run that later completes the phase asks for it even
when every item is skipped by then, and asks once. `state forget --phase NAME`
drops the debt along with the phase.

---

## Steps

Every step in `spec.phases[].steps[]` has the same envelope, whatever it
installs:

```yaml
- name: base-packages           # unique across the WHOLE profile
  kind: dnf-packages            # required, from the kind table below
  description: "Everything a shell needs"
  enabled: true                 # false leaves the step out
  when:
    distribution: fedora
  execution:
    continueOnError: false      # overrides the kind's own default
  spec:
    packages: [git, curl]
    probeCommand: "command -v git"
```

| Field | Required | Description |
|---|---:|---|
| `name` | no | Unique across the whole profile, not merely within the phase. Defaults to `<phase>-<kind>`; see [Shorthand](#shorthand). |
| `kind` | yes | One of the ids in the kind table. Surrounding space and case are normalized before lookup. |
| `description` | no | One line, shown in plans and reports. |
| `enabled` | no | `false` leaves the step out of the plan. It is still validated, and listed among the skipped entries as `disabled (enabled: false)`. Mostly set from an overlay. |
| `when` | no | Host condition for this step. Host facts are settled when the profile loads; `commands` / `commandExists` are asked when the run reaches the step, so they see tools installed earlier in the same run. |
| `execution.continueOnError` | no | Overrides the kind default and `spec.continueOnError`. |
| `spec` | all but Control | The kind-specific payload. |

Step names are unique profile-wide because they are the handle for
`state forget`, `explain --item`, and the TUI selector — a name that identified
two different things would make each of those ambiguous.

`spec.probeCommand` is accepted by every kind that has an observable footprint.
It answers "is this already here" without changing anything, which is what lets
`apply` skip the step when it is already done and `status` report it.

A `probeCommand` describes the whole step, not any one item of it. During an
apply it is asked once, before the first item of the step that it answers for
runs, and that answer stands for the rest of the step: when it succeeds every
item it answers for is skipped, and when it fails every one of them runs, in
order — even if an earlier item's work would make it succeed by the time a
later one is reached. A step whose later items must be judged on what its
earlier items left behind is two steps, each with its own `probeCommand`. A
typed probe (packages, repositories, git config and the like) still answers
for its own item, and takes precedence over a `probeCommand`. The exceptions
are `tool-packages` on the cargo backends, `sdkman-packages` and
`system-setting`: their typed probes are newer than the `probeCommand` many
profiles already wrote for them, so a declared `probeCommand` answers for those
instead, for example when a crate installs under another name than the one the
profile lists.

Control kinds may carry nothing but a name: they describe an interaction rather
than an installation, so `spec` is optional for them and required for everything
else.

### What later steps can see

An installer that puts a tool in your home directory normally ends with "open a
new shell". A bootstrap run cannot, and does not have to: every command Fluxion
starts, every `when` guard and every probe sees an environment that is brought
up to date before and after each command.

Three things feed it:

1. **Well-known per-user directories**, put in front of `PATH` as soon as they
   exist: `$CARGO_HOME/bin` (`~/.cargo/bin`), `~/.local/bin`, `$GOBIN` or
   `$GOPATH/bin` (`~/go/bin`), `~/.juliaup/bin`, `$PNPM_HOME`
   (`~/.local/share/pnpm`), `~/.pyenv/bin` and `~/.pyenv/shims`, `~/.bun/bin`,
   `~/.deno/bin`, and `candidates/*/current/bin` under `$SDKMAN_DIR`
   (`~/.sdkman`). So `rustup` followed by `cargo-packages`, or `uv` followed by
   `tool-packages` with `backend: uv-tool`, works in one run with nothing
   declared. A directory already on your `PATH` keeps its place. `~/.local/bin`
   is the one that does not wait to exist: an installer told to install there
   may check that it is on `PATH` before creating it (dotenvx does).
2. **`exports:`** on a `toolchain`, `shell-scripts` or `commands` step, for
   anything nobody could guess:

   ```yaml
   - name: go
     kind: shell-scripts
     spec:
       scripts:
         - script: ./install-go.sh        # unpacks Go into ~/.go
           creates: ~/.go/bin/go
       exports:
         path: ["~/.go/bin"]              # absolute; ~ and ${HOME} expand
         env:
           GOPATH: "${HOME}/.go-workspace"
         source: ["~/.go/env.sh"]         # files to source, as a shell would
   ```

   `path` and `source` each take a list, or one string for a single entry.
   `path` entries are added once the directory exists. `env` is set from the
   start of the run. Each `source` file is sourced by bash once it exists, and
   again whenever it changes; whatever it sets — exported or not — is exported
   to later steps. A file that fails or takes longer than ten seconds is
   ignored.

   Sourcing a file runs it. That happens when Fluxion first asks the host
   something — a probe, a `when` check, a command — so `apply`, `dry-run`,
   `status`, `diff` and a probing `plan` see what the file sets, and
   `validate`, `plan --no-probe`, `graph`, `list` and `lint`, which only read
   the profile, source nothing.
3. **The toolchain kinds' own files**: an `NVM` toolchain sources
   `~/.nvm/nvm.sh` and an `SDKMAN` one `~/.sdkman/bin/sdkman-init.sh`, so
   `npm` and `mvn` are found once a version is installed. `nvm.sh` is sourced
   again when nvm's default alias or its set of installed versions changes,
   so a Node installed by one step is on PATH for the next.
   `postInstallEnvSource` is the older spelling of one `exports.source` entry.

Exports are declared for the whole profile, not replayed step by step: a step
that is skipped because its work is already done still leaves its directory on
`PATH` for the steps after it, and `status` and `diff` see the same environment
`apply` does.

None of this reaches a command run with `sudo`. sudo resets the environment,
and a directory in your home has no business on root's `PATH`.

### Conditions

`when` selects or skips a phase, a step, or a single item of a `commands`,
`shell-scripts` or `file-writes` step, from facts about the host.

```yaml
when:
  distribution:
    oneOf: [debian, ubuntu]
  architecture: amd64
  commandExists: apt
```

Every field that is present must match (they are ANDed); the values inside one
field are alternatives (ORed).

| Field | Meaning |
|---|---|
| `distribution`, `distributions` | The host's own `/etc/os-release` `ID`, **or** the base distribution Fluxion maps it to. On CachyOS (`ID=cachyos`, `ID_LIKE=arch`) both `cachyos` and `arch` match; on plain Arch only `arch` does. So `arch` means "Arch and everything built on it" and `cachyos` means CachyOS alone. Likewise `ubuntu` matches Pop!\_OS and Linux Mint, each of which also matches its own ID. A derivative Fluxion has no name for is mapped through its `ID_LIKE`. `archlinux` is accepted for `arch`. |
| `os`, `osFamily` | The distribution family: `arch`, `debian`, `fedora` or `suse` (`rhel`/`redhat` mean `fedora`, `opensuse` means `suse`). Coarser than `distribution`: `debian` here matches Debian and Ubuntu alike. |
| `version` | The host `VERSION_ID`. Compared as written; there is no alias table. |
| `codename` | The host `VERSION_CODENAME`. Compared as written. |
| `architecture`, `architectures` | `amd64` (also written `x86_64`, `x64`) or `arm64` (`aarch64`). |
| `hostname` | The short host name, compared case-insensitively. A matcher written with a domain (`tower.lan`) is cut at the first dot too, so it matches the host `tower`. |
| `gpu` | The vendor of a display adapter present: `amd`, `intel`, `nvidia`, `other`, or `none` for a machine that has no display adapter. A machine with an Intel iGPU and an NVIDIA card matches both. A machine whose GPU is not a PCI device (Apple Silicon, a Raspberry Pi) has no vendor Fluxion can read, and the fact is undetected rather than `none`. |
| `chassis` | `laptop`, `desktop`, `server` or `other`, from the SMBIOS chassis type; a machine with a battery of its own counts as a laptop when SMBIOS does not say. The battery of a wireless mouse or keyboard does not count. |
| `virtualization` | `none` (bare metal), `vm` or `container`. A guest is recognised by the `hypervisor` CPU flag or by the hypervisor's name in the DMI strings; where neither can be read the fact is undetected rather than `none`. |
| `env` | Environment variables. `env: NAME` or `env: [A, B]` requires each to be set and non-empty; `env: {NAME: value}` requires a value, which may be a list of alternatives. |
| `commands` | Every listed command must exist on `PATH`. |
| `commandExists` | At least one listed command must exist on `PATH`. |
| `oneOf` | A list of nested `when` blocks; matches when any of them does. |

A matcher may be a string, a list of strings, or an object with `oneOf`,
`equals`, or `value`.

```yaml
- name: amd-gpu-tools
  kind: pacman-packages
  when: {gpu: amd}
  spec: {packages: [radeontop]}
- name: intel-media
  kind: pacman-packages
  when: {gpu: intel}
  spec: {packages: [intel-media-driver]}
- name: laptop-power
  kind: pacman-packages
  when: {chassis: laptop, virtualization: none}
  spec: {packages: [power-profiles-daemon]}
```

`fluxion facts` prints the value of every one of these on the current machine;
see [commands.md](commands.md#facts). The hardware facts are read from sysfs
and need no extra package: `gpu` from the PCI display-class devices,
`chassis` from DMI and the power supplies, `virtualization` from the CPU
flags, DMI and the marker files container runtimes leave.

**`when` fails closed.** A guard Fluxion cannot evaluate is a validation
error, not a guard that is dropped:

- an unknown or misspelt field (`distro: fedora`);
- a matcher that names no value, including an object without `oneOf`,
  `equals` or `value`;
- an empty block (`when: {}`);
- a word outside a closed vocabulary — `os`, `architecture`, `gpu`, `chassis`
  and `virtualization` each accept only the values listed above, so
  `architecture: amd46` is a typo rather than a guard that matches nothing;
- the reserved fields `files`, `vars` and `expression`, which are rejected
  until Fluxion has typed semantics for them.

`distribution`, `version`, `codename` and `hostname` are free text, because
the host defines their vocabulary; a value no host reports simply never
matches. A fact that could not be detected on this machine matches nothing —
not even `gpu: none` — so the guarded work is skipped rather than guessed at.

**Skipped work is still validated.** A step or phase whose `when` is unmet on
this host is parsed and checked exactly like one that will run, so `validate`
answers "is this profile valid" rather than "is the part this machine selects
valid".

Skipped work is reported with its reason — `when.distribution is cachyos
(arch), needs fedora` — in `plan`, `dry-run`, `apply --no-tui`, and the TUI.

---

## `spec.sources`

`spec.sources` declares the package repositories and Flatpak remotes the
profile's packages come from. Each entry is set up **immediately before the
first step that installs with its package manager** — not before the run
starts. A profile can therefore install a manager and declare its sources in
one file: on Arch, `flatpak` comes from a `pacman-packages` step, and the
`flatpak` section below is applied after that step and before the first
`flatpak-packages` step. Entries of one section run in declaration order.

If a source cannot be set up, every step that installs with that manager is
reported as failed without running, and the rest of the run carries on under
the usual `continueOnError` rules.

Sections for a manager no selected step uses are reported as skipped rather
than applied: adding a Debian repository on a Fedora host is work the user
asked for but the machine cannot use.

```yaml
spec:
  sources:
    apt:
      - name: docker
        kind: apt-repository
        spec:
          source: deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu noble stable
          sourceList: /etc/apt/sources.list.d/docker.list
          signingKeyUrl: https://download.docker.com/linux/ubuntu/gpg
          keyring: /etc/apt/keyrings/docker.gpg
          checksum:
            algorithm: sha256
            value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
    dnf:
      - name: docker
        kind: rpm-repository
        spec:
          id: docker
          baseUrl: https://download.docker.com/linux/fedora/$releasever/$basearch/stable
          repoFile: /etc/yum.repos.d/docker.repo
          gpgKeyUrl: https://download.docker.com/linux/fedora/gpg
          checksum:
            algorithm: sha256
            value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
    zypper:
      - name: packman
        kind: zypper-repository
        spec:
          id: packman
          baseUrl: https://ftp.gwdg.de/pub/linux/misc/packman/suse/openSUSE_Tumbleweed/
          repoFile: /etc/zypp/repos.d/packman.repo
          gpgKeyUrl: https://ftp.gwdg.de/pub/linux/misc/packman/suse/openSUSE_Tumbleweed/repodata/repomd.xml.key
          autoRefresh: true
          checksum:
            algorithm: sha256
            value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
    flatpak:
      - name: flathub
        kind: flatpak-remote
        spec:
          remote: flathub
          url: https://flathub.org/repo/flathub.flatpakrepo
          scope: system
          checksum:
            algorithm: sha256
            value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

The sections are `apt`, `dnf`, `rpm` (an alias for `dnf`), `zypper`, `pacman`
and `flatpak`, and each entry's `spec` is exactly the corresponding repository
kind's:

```yaml
spec:
  sources:
    pacman:
      - name: chaotic-aur
        kind: pacman-repository
        spec:
          server: https://cdn-mirror.chaotic.cx/$repo/$arch
          sigLevel: Required DatabaseOptional
          signingKey:
            fingerprint: 0123456789ABCDEF0123456789ABCDEF01234567
            keyserver: keyserver.ubuntu.com
```

A `pacman` section applies when the profile installs with pacman, paru or yay.

An entry's `kind` is optional — the section already decides it — and is an
error when it names a different kind. Entries are validated whether or not
this host will use them, and a section name outside this list is an "unknown
field" error rather than something silently ignored.

The repository and remote kinds these sections use are also available as
ordinary phase steps. Use `sources` to say "these packages come from here" once,
and a phase step when the repository has to be added at one particular point of
the run — for example before a `commands` step that calls the package manager
itself, which `sources` cannot see.

---

## Kinds

`fluxion kinds` prints this list from the same table `validate` accepts and the
executor runs, so the three cannot drift apart. It is reproduced here in the
same order.

| Kind | Category | What it does |
|---|---|---|
| `apt-packages` | Packages | Install packages with apt. |
| `aur-packages` | Packages | Install AUR packages with paru or yay. |
| `aur-helper` | Installer | Make sure an AUR helper (paru or yay) is installed. |
| `cargo-packages` | Packages | Install crates with cargo. |
| `dnf-packages` | Packages | Install packages with dnf. |
| `pacman-packages` | Packages | Install packages with pacman. |
| `zypper-packages` | Packages | Install packages with zypper. |
| `sdkman-packages` | Sdkman | Install SDKMAN candidates such as java or maven. |
| `flatpak-packages` | Apps | Install Flatpak applications. |
| `shell-scripts` | Installer | Run local or HTTPS-fetched shell scripts. |
| `commands` | Installer | Run shell or direct argv commands. |
| `file-writes` | Installer | Write files from inline content or a source path. |
| `nerd-fonts` | Installer | Install Nerd Font families via nerd-fonts-installer. |
| `dotfiles-apply` | Installer | Apply a Dotbot configuration via dotbot. |
| `binstaller-profile` | Installer | Install binaries from a binstaller BinaryDistributionProfile. |
| `user-groups` | Installer | Add the user to groups. Append-only; never removes membership. |
| `git-config` | Installer | Set git config entries at global, system or local scope. |
| `git-repo` | Installer | Clone git repositories at an exact commit. |
| `systemd-unit` | Installer | Enable, mask, start or stop systemd units. |
| `system-setting` | Installer | Set timezone, hostname, locale, NTP and the RTC mode. |
| `system-update` | Installer | Refresh package metadata or upgrade every installed package. |
| `gpg-key` | Installer | Import repository signing keys into a keyring. |
| `tool-packages` | Installer | Install via a language tool: cargo-binstall, pipx, snap, uv, npm, go. |
| `toolchain` | Installer | Install a language toolchain from its official installer script. |
| `oh-my-zsh` | Installer | Install Oh My Zsh at a pinned commit. |
| `default-shell` | Installer | Change the user's login shell. |
| `apt-repository` | Installer | Add an apt repository, with its signing key. |
| `rpm-repository` | Installer | Add a dnf/yum repository, with its signing key. |
| `zypper-repository` | Installer | Add an openSUSE repository, with its signing key. |
| `pacman-repository` | Installer | Add a pacman repository to pacman.conf. |
| `flatpak-remote` | Installer | Add a Flatpak remote from a verified descriptor. |
| `interrupt` | Control | Write a resumable checkpoint and stop cleanly. |
| `shell-reload` | Control | Re-exec the shell so earlier environment changes take effect. |
| `assert` | Control | Fail the run unless a command succeeds. |
| `manual` | Control | Describe a step the user has to carry out by hand. |

An unknown kind is refused with a did-you-mean suggestion drawn from this same
list, so a typo names its own fix.

---

## Package kinds

The system package kinds install every package that needs installing in **one
transaction**, and when that fails, each item in a **separate process**, so one
bad name never costs the rest of the list. A single transaction of twenty
packages fails entirely on the first typo and leaves you with nothing, including
the nineteen that were fine; the fallback is what gets you those nineteen.
`cargo-packages`, `flatpak-packages` and `tool-packages` always install one
item per process.

```yaml
- name: core-cli-tools
  kind: dnf-packages
  spec:
    continueOnError: true        # default: true
    packages:                    # required, at least one item
      - git
      - curl
```

Package names are rejected when they are blank, look like an option (`-x`), or
contain shell metacharacters. Duplicates are reported as warnings — installing
something twice is wasteful rather than wrong, and refusing would block a
profile assembled from two fragments.

`validate` also checks the kind against `spec.target.os.distribution`: Fedora
installs with dnf, Arch with pacman, paru, or yay, Debian and Ubuntu with apt,
openSUSE with zypper. A profile targeting Fedora that installs with apt would
otherwise fail late and confusingly.

A step whose `when` narrows the distribution or OS family is exempt from that
check, because it is explicitly meant for a machine other than the declared
target — that is how one profile bootstraps several distributions. Guards on
anything else, such as `architecture`, do not exempt it: they say nothing about
which distribution the step will run on. `cargo-packages` is never checked,
since cargo owns its own tree rather than the distribution's.

Items may also be objects with a `name`, which is what `fluxion import` emits.

### Removing packages: `state: absent`

`pacman-packages`, `aur-packages` and `flatpak-packages` take `state`, which is
`present` (the default) or `absent`. A step with `state: absent` declares that
its packages must **not** be installed:

```yaml
- name: debloat
  kind: pacman-packages
  spec:
    state: absent
    packages: [cachyos-hello, nano]
```

In the short form: `- pacman-packages: {state: absent, packages: [nano]}`.

This is the only removal Fluxion performs, and it is always explicit. A
package that merely disappears from a profile is not removed — `status` lists
it as recorded but no longer declared, and it stays installed. To have it
gone, here and on every other machine the profile is applied to, name it in a
`state: absent` step and leave it there.

- Each package is asked about first. One that is not installed is left alone
  and reported `skipped: already absent`; applying the profile again changes
  nothing.
- pacman is asked about the name exactly as `pacman -R` would take it: a
  package of that name, or a group of that name with any member still
  installed (the installed members are what is removed). A name that is only
  *provided* by another package is absent already — `pulseaudio` on a machine
  where `pipewire-pulse` stands in for it — and the provider is not touched;
  name the provider to remove it. A repository prefix (`extra/nano`) is
  ignored: the local database has no such thing.
- An installed one is removed with `sudo pacman -Rns --noconfirm NAME` — the
  package, the dependencies nothing else needs, and its config backups. AUR
  packages are removed with pacman too: once built they are ordinary pacman
  packages, and the helper is not involved.
- A Flatpak application is removed from one installation, named by `scope`
  as on the installing kind: `system` (the default) runs
  `sudo flatpak uninstall --system --noninteractive -y ID`, `user` runs
  `flatpak uninstall --user --noninteractive -y ID`. Only that installation
  is asked whether the application is there, so the user's copy can be
  removed while the system's stays, or the other way round.
- pacman refuses to remove a package another installed package depends on.
  That item then fails with pacman's message; Fluxion does not cascade.
- `plan` lists the items as `remove NAME`, under a step of type
  `package-removal`, and `dry-run` shows the exact `pacman -Rns` command, so a
  removal cannot be mistaken for an installation. `status` reports `absent`
  or `still installed`.
- A package that one selected step installs and another removes is a
  validation error: the two would undo each other on every apply. `extra/tree`
  and `tree` are the same package for this; a Flatpak application in the user
  installation and the same one in the system installation are not. Steps a
  `when` leaves out on this machine are not compared, so a profile can install
  a package on one machine and remove it on another.
- `actions` cannot be combined with `state: absent`, and the other package
  kinds do not accept `state`.

### `apt-packages`, `dnf-packages`, `pacman-packages`, `zypper-packages`

The system package managers. Each takes `packages`, an optional
`continueOnError`, an optional `timeout`, and optional pre-install `actions`:

```yaml
- name: base
  kind: apt-packages
  spec:
    actions:
      - action: update
      - action: upgrade
    timeout: 45m                 # optional; see below
    packages: [git, curl]
```

On Arch and its derivatives, and on openSUSE:

```yaml
- name: base
  kind: pacman-packages
  spec:
    packages: [git, base-devel, zsh]

- name: base
  kind: zypper-packages
  spec:
    actions:
      - action: refresh
    packages: [git, zsh]
```

`timeout` is how long one install command may run, in the same forms
`system-update` accepts (`90m`, `PT3H`). Left out, a command gets 10 minutes
per package it installs; with pacman it gets at least 2 hours, because one
package can be several gigabytes and killing pacman in the middle of a
transaction is the expensive kind of failure. A declared `timeout` applies to
each command as written, whether it installs one package or the whole list,
and to the step's pre-install actions.

| Kind | Accepted actions |
|---|---|
| `apt-packages` | `update`, `upgrade`, `dist-upgrade` |
| `dnf-packages` | `check-update`, `upgrade`, `swap`, `groupupdate`, `group-update` |
| `pacman-packages` | `sync-upgrade`, `syu`, `upgrade` |
| `zypper-packages` | `refresh`, `update`, `dup`, `dup-from` |

An action may be a bare string or an object with `action` and `args`.

Actions prepare for the install, so they run when — and only when — at least
one package of the step is going to be installed; a step whose packages are
all present runs nothing. They are not recorded in state, and `status` lists
them as installed with `runs when this step installs a package`.

Actions run first, one process each. The packages that still need installing —
only what the probes report missing, or everything under `--force` — then go into one `install` transaction. If that fails, each is
installed in its own process, so a bad name fails only its own item. Each
package is reported and recorded as its own item either way; the batch's output
and time are shown against the first package in it.

#### pacman specifics

**A declared package is an explicitly installed one.** pacman records why each
package is on the machine: asked for by name, or pulled in as a dependency. A
dependency nothing needs any more is an orphan, and `pacman -Rns` — what
`state: absent` runs, and what `pacman -Rns $(pacman -Qdtq)` cleans up with —
removes orphans. So a package listed under `pacman-packages` or `aur-packages`
that is installed, but as a dependency, is not converged: `status` and `diff`
show it as `drifted: installed as a dependency…`, and `apply` runs
`pacman -D --asexplicit NAME` for it rather than installing it again. The
reason is read from pacman's local database in `/var/lib/pacman/local`; with a
`DBPath` elsewhere the check is not made.

- **Installs are `pacman -S --needed --noconfirm`.** A package that is already
  current is left alone, so applying the same profile again reinstalls nothing
  and runs no hooks.
- **Names may be anything `pacman -S` accepts**: a package, a package group
  (`xorg-fonts`, `gnome`), or a repository-qualified name (`extra/git`). A
  group counts as installed when every member the sync databases list for it
  is; a qualified name is looked up under the package's own name.
- **There is no `pacman -Sy` on its own.** Refreshing the databases without
  upgrading leaves the next install running against a system older than its
  databases, which Arch does not support. The actions are all the full
  upgrade, and `system-update` does not accept `refreshOnly` for pacman.
- **Every upgrade is keyrings first.** Wherever Fluxion refreshes and
  upgrades — a `syu` action, the stale-database retry below, the sync after a
  `pacman-repository` change, `system-update` — it runs the two commands
  described under [`system-update`](#system-update): the installed keyring
  packages with `pacman -Sy --needed`, then `pacman -Su`. On a host with no
  keyring package from a configured repository it is one `pacman -Syu`.
- **Stale databases are answered with refresh + upgrade + install.** When the
  install fails because the mirror no longer has a file the local sync
  database names (`failed retrieving file … 404`), Fluxion says so and runs
  the install again as `pacman -Su --needed <packages>` behind the keyring
  refresh (or one `pacman -Syu --needed <packages>`). That upgrades the whole
  system, which is the only supported way to install anything at that point.
  To choose when the upgrade happens, put a `system-update` step ahead of the
  packages. `aur-helper` answers the same failure the same way for the
  packages it installs with pacman.
- **A failed upgrade stops every later pacman install of the run.** The
  refresh can succeed and the upgrade after it fail — a file or package
  conflict, a signature, a full disk. The system is then older than its
  databases, and `pacman -S` from there is a partial upgrade. Fluxion asks
  `pacman -Qu` after any upgrade of its own that failed; while that lists
  something (packages held back with `IgnorePkg` do not count), every
  `pacman-packages` and `aur-packages` item and the `aur-helper` step fail
  with `not installing against databases newer than the system` instead of
  installing, and nothing is installed one at a time behind a failed retry.
  Get `sudo pacman -Syu` through and apply again. An upgrade that failed
  before the databases moved (no network) leaves nothing pending and blocks
  nothing.
- **A prompt `--noconfirm` cannot answer fails the item at once.** pacman's
  stdin is closed, and `--noconfirm` answers a conflict ("Remove cronie?
  [y/N]") with no. The item fails with pacman's own explanation — which two
  packages conflict — and the packages that conflict with nothing are still
  installed. Fluxion does not remove a package to make room for another;
  remove it yourself or in a `commands` step first.
- **A name that does not exist fails only itself.** pacman rejects the whole
  transaction for one unknown target, so the list is then installed one
  package at a time: the good names are installed, the bad one is reported as
  `target not found: <name>`, and `apply` exits 5.

### `aur-packages`

```yaml
- name: aur-tools
  kind: aur-packages
  spec:
    packageManager: paru        # required: paru | yay
    timeout: 2h                 # per package; default 2h
    packages:
      - visual-studio-code-bin
      - tty-clock-git
```

This is the one package kind whose manager is a choice rather than a property of
the kind, because paru and yay are interchangeable. AUR helpers refuse to run as
root and escalate themselves for the pacman steps that need it, so Fluxion never
wraps them in `sudo`.

The helper has to be installed before this step runs. Put an
[`aur-helper`](#aur-helper) step ahead of it; without the helper every package
of the step fails at once with a message that says so.

**What runs.** The whole list in one helper invocation, and one per package if
that fails:

```text
paru -S --needed --noconfirm --skipreview --sudoloop --sudoflags -n PACKAGES…
yay  -S --needed --noconfirm --answerclean None --answerdiff None --answeredit None --sudoflags -n PACKAGES…
```

- `--needed`: a package that is installed and current is not rebuilt.
- A name the helper finds in a pacman repository is installed from there — on
  CachyOS many AUR packages are in the `cachyos` repository — so a list written
  for plain Arch works unchanged.
- A package counts as installed when `pacman -Q NAME` knows it, whichever way
  it got there. That includes `-git` packages: Fluxion does not rebuild one
  because its upstream moved. Upgrading is the helper's job (`paru -Syu`).
  One that pacman holds as a dependency is marked as explicitly installed —
  see [pacman specifics](#pacman-specifics).

**PKGBUILD review.** There is none during a run. Fluxion runs the helper
unattended, with its input closed, so the review, diff and edit prompts are
switched off rather than left to hang. A PKGBUILD is a shell script that runs
as you; listing a package under `aur-packages` is the statement that you have
read it or trust its maintainer. Review a new package once by hand
(`paru -G NAME`, or `paru -S NAME` interactively) before adding it.

**sudo.** The helper calls `sudo pacman` itself: once for repository
dependencies before the build and once to install the result. Fluxion passes
`--sudoflags -n`, so those calls never prompt. They succeed when sudo needs no
password or a credential is cached for the terminal the run was started from,
and otherwise fail immediately with `sudo: a password is required` — where,
without `-n`, the helper would stop in the background waiting for a password
nobody can type. paru keeps the credential fresh during a long build
(`--sudoloop`); yay's equivalent ignores `--sudoflags` and would prompt, so
with yay a build longer than sudo's timestamp timeout relies on the run's own
sudo session.

**Timeout.** An AUR package is a build. Each package gets `timeout` (default
two hours; the batch gets that per member).

### `aur-helper`

```yaml
- name: aur-helper
  kind: aur-helper
  spec:
    helper: paru                # paru | yay; default paru
    package: paru-bin           # AUR package to build; default <helper>-bin
    commit: 0123456789abcdef0123456789abcdef01234567   # optional pin
    timeout: 30m                # for the build; default 30m
```

Makes sure the helper is on `PATH`, by the cheapest means that works:

1. It already is: nothing happens.
2. A configured pacman repository has a package of that name — the `cachyos`
   repository has both paru and yay, and a third-party repository you added
   may: `pacman -S --needed --noconfirm HELPER`.
3. Otherwise it is built from the AUR, as the Arch wiki describes:
   `pacman -S --needed base-devel git`, `git clone
   https://aur.archlinux.org/PACKAGE.git` into a scratch directory, the
   dependencies its `.SRCINFO` lists that pacman reports missing, `makepkg`,
   and `pacman -U` on the result.

makepkg runs as the invoking user — it refuses root, and Fluxion refuses to
`apply` as root for the same reason. Only the pacman calls around the build are
privileged, and they go through Fluxion's own non-interactive sudo; makepkg is
never asked to install dependencies or the package itself, because it would
call sudo on its own to do so.

The default `-bin` package repacks the upstream release binary, so the
bootstrap needs no compiler. Set `package: paru` to compile from source. The
build runs the PKGBUILD that is current in the AUR; `commit` pins it to one
commit of `https://aur.archlinux.org/PACKAGE.git` that you have read.

`status` and `diff` report the step by whether the command exists, so a helper
you installed by hand satisfies it.

### `cargo-packages`

```yaml
- name: crates
  kind: cargo-packages
  spec:
    packages: [cargo-edit]
```

Each crate is built with `cargo install --locked <crate>`, so the dependency
versions are the ones the crate's author shipped in its `Cargo.lock` rather than
whatever resolves today. `cargo` is found in `~/.cargo/bin` when a `toolchain`
step earlier in the same run installed it; a C linker (`gcc`) has to be
installed too, which rustup does not do.

Each crate is probed in `cargo install --list`, asking the same `cargo` the
`tool-packages` probe below does: the one on `PATH`, else `$CARGO_HOME/bin/cargo`.

Prefer `tool-packages` with the `cargo-binstall` backend where a prebuilt binary
exists: it downloads in seconds instead of compiling for minutes.

### `sdkman-packages`

```yaml
- name: jvm
  kind: sdkman-packages
  spec:
    packages:
      - candidate: java
        version: "21.0.4-tem"
      - maven
```

Items are candidate strings or `{candidate, version}` objects. SDKMAN has no
argv interface — it is a set of shell functions — so each candidate is installed
by a bash that sources `$SDKMAN_DIR/bin/sdkman-init.sh` (`~/.sdkman` by default)
and runs `sdk install`. The candidate and version are passed to that shell as
arguments and are also rejected unless they are inert (letters, digits, `.`,
`_`, `+`, `-`).

SDKMAN itself has to be there first: install it with a `toolchain` step of kind
`SDKMAN` earlier in the run, and with `zip` and `unzip` from the system package
manager, which its installer needs. Without it the item fails saying so.

Nothing is asked. Installing a second version of a candidate makes SDKMAN ask
whether it should become the default; Fluxion answers yes, so of several
versions of one candidate the last one listed ends up as `current`. A candidate
that is already installed is left as it is.

One step may list several versions of a candidate — `{candidate: java,
version: "17.0.12-tem"}` and `{candidate: java, version: "21.0.4-tem"}` — and
each is an item of its own, shown and recorded as `java@17.0.12-tem` and
`java@21.0.4-tem`. A candidate listed once is the item `java`, pinned or not.

Candidates have a built-in probe that reads SDKMAN's directory (`SDKMAN_DIR`,
or `~/.sdkman` when it is unset, as `sdkman-init.sh` does): an unpinned
candidate is installed when `candidates/<candidate>/current` resolves to a
version, reported as that version, and a pinned one when
`candidates/<candidate>/<version>` exists, whichever version is the default.
No `probeCommand` is needed.

### `flatpak-packages`

```yaml
- name: desktop-apps
  kind: flatpak-packages
  spec:
    remote: flathub             # default: flathub
    scope: system               # system | user; default system
    timeout: 1h                 # per application; default 1h
    apps:                       # `appIds` is accepted as an alias
      - com.spotify.Client
      - org.telegram.desktop
      - org.freedesktop.Platform//24.08
```

**Scope.** Flatpak has two installations with separate remotes and separate
applications: the system-wide one (`/var/lib/flatpak`) and one per user
(`~/.local/share/flatpak`). Every command Fluxion runs names one, so flatpak
never has to guess or ask:

| `scope` | Command |
|---|---|
| `system` | `sudo flatpak install --system --noninteractive -y REMOTE ID` |
| `user` | `flatpak install --user --noninteractive -y REMOTE ID` |

System scope goes through sudo rather than through polkit. Without sudo,
flatpak asks its system helper over D-Bus and polkit decides — a dialog on a
desktop session, and a failure (`Unable to connect to system bus`) over ssh, on
a console or in a container. `user` needs no privilege at all.

The remote must exist in the same installation: an application cannot be
installed for the user from a remote that was only added system-wide.
`validate` warns when the profile itself declares the remote in the other
scope only.

**Ids.** Each id is handed to `flatpak install` as written, so it may name an
extension or runtime as well as an application — an OBS Studio plugin
(`com.obsproject.Studio.Plugin.DroidCam`), a GTK theme — and may carry an
architecture and branch (`ID//BRANCH`, `ID/ARCH/BRANCH`, with an optional
leading `app/` or `runtime/`) to pick one of several. The runtime an
application needs is installed with it; you do not list it.

**Probe.** `flatpak list --system|--user --columns=application,arch,branch`:
every installed ref of that installation, runtimes included, matched on the
parts the id gives. An application installed for the user does not satisfy a
step that declares it system-wide. No `probeCommand` is needed.

**Timeout.** Per application, one hour by default: the first application of a
run usually brings a platform runtime of more than a gigabyte with it.

Flatpak itself has to be installed first — on Arch, with a `pacman-packages`
step. Until it is, each item fails at once and says so. Declare the remote
with `flatpak-remote`, or under `spec.sources`, rather than hiding it in a
shell command where nothing verifies it.

---

## Installer kinds

### `shell-scripts`

```yaml
- name: setup-scripts
  kind: shell-scripts
  spec:
    shell: bash                  # step default: bash, sh or zsh
    scripts:
      - name: local
        script: ./scripts/setup.sh
        shell: zsh               # per-item override
        args: [--quiet]
        cwd: /tmp
        sudo: false
        allowedExitCodes: [0]
        timeout: 10m
      - name: remote
        url: https://example.org/install.sh
        sha256: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
      - name: inline
        shell: bash              # required here: there is no shebang to read
        content: |
          set -euo pipefail
          loginctl enable-linger "$1"
        args: ["${USER}"]
```

Each item defines exactly one of `script`, `url` or `content`.

A local `script` is an operator-controlled filesystem input and must not carry
`sha256`. A remote `url` must be HTTPS without user-info and requires the
SHA-256 of the exact response bytes; Fluxion downloads and verifies it before
execution, including under `sudo`, and removes the temporary file afterwards.
An inline `content` body is written into the run's private workspace at mode
`0500` and run as a file — never as `bash -lc <body>`, which would put it in
process listings and break `$0` and `$@`. It must not carry `sha256`: the bytes
are already in the profile, which is the trust root.

`${...}` is refused inside `content`, as it is for `commands` and `unless`: the
body goes straight to an interpreter, so substituting into it would be an
injection point. Pass data through `args` or `env`, which cross as separate
argv entries and do interpolate.

### Choosing the interpreter

`shell` accepts `bash`, `sh` or `zsh` — a bare name, not a path. An absolute
path is refused and points at `commands`, which takes an `argv` for anything
else. Precedence:

1. the item's `shell`
2. the step's `shell`
3. the file's `#!` line, for a local `script:` only
4. `/bin/bash`

A remote `url:` script does not consult its shebang: the bytes do not exist
when `plan` runs, so reading them at execute time would make the preview and
the run disagree. Declare `shell:` to choose its interpreter, or it is bash.

It reaches argv as the bare name so that under `sudo` the target is resolved
against the root-owned system directories rather than a hardcoded location.

### When a script or command runs again

A script or command with nothing to ask the host about runs once and is then
skipped on the record of that run. The record is of that item's own input: an
inline body, the bytes of a local `script:` file, a remote script's `sha256`,
the command or argv, and the item's `args`, `env`, `sudo`, `shell` and working
directory. Editing any of them runs that item again on the next apply.
Editing or adding a different item of the same step does not. A variable
whose name marks it as a secret counts by name, so rotating a token does not
run anything again.

`creates` and `unless` are asked of the host before every run, and by
`status`, `diff`, `plan` and `dry-run`: they are the item's probe. An item
whose `creates` path exists, or whose `unless` command exits 0, is in place
and does not run — including on a machine where the work was done before
Fluxion was ever applied. One whose guard does not hold runs, even if an
earlier apply ran it: a guard that the command never makes true means the
command runs on every apply, and `status` reports it as missing. A step-wide
`probeCommand`, where there is one, decides for all of the step's items
instead; the guard is then still honoured when the item is reached.

Item fields are `name`, `shell`, `args`, `cwd` or `workingDir`, `env`, `sudo`,
`allowedExitCodes`, `creates`, `unless`, `confirm`, `timeout`, `timeoutSeconds`,
and `when`. A bare string in `scripts` is a local path. An item whose `when`
is unmet on this host is left out and listed as skipped; the rest of the step
still runs.

An inline `content` body is handed to its interpreter untouched: Fluxion
substitutes nothing into it, so `${1:-default}` and `${array[@]}` are the
shell's. Pass profile values in through `env` or `args`.

Relative script, working-directory, and `creates` paths resolve from the
directory holding the profile, which is also the default working directory.

A shebang is read the way the kernel reads it: the interpreter, then the rest of
the line as one argument. `#!/bin/bash -e` runs with `-e`, and
`#!/usr/bin/env bash` runs `env bash <file>`. The file is always handed to the
interpreter as an argument, so it does not need the execute bit. A script with
no shebang runs under `/bin/bash`.

Scripts and commands run with stdin closed and no terminal of their own: one
that asks a question gets end-of-file, not a hung run. That includes a sudo
password: the run's sudo session is acquired before the first step and kept
alive, so a `sudo` inside the script finds it valid and never prompts — see
[privileges.md](privileges.md). `step.spec.exports` makes what a script
installs visible to later steps — see
[What later steps can see](#what-later-steps-can-see).

#### `sudo: true` and `env`

With `sudo: true` the script runs as root, through `sudo -n`. sudo discards the
environment it is started with, so the item's `env` is handed across explicitly,
as `sudo env NAME=value … <interpreter> <script>`. Three consequences:

- the script sees the declared variables and root's own `HOME`, not yours;
- a variable that is a secret — `sensitive: true`, or a name that says so, like
  `API_TOKEN` — is never an argument: its value would be in the process list
  for as long as the script runs, and in sudo's log afterwards. Secrets are
  written to a file only you and root can read, which root's shell sources
  before it becomes the command, and which is removed when the command ends:
  `sudo sh -c '…' fluxion-env <file> <interpreter> <script>`. The other
  variables are arguments, visible to anyone who can list processes;
- `unless:` is always evaluated as you, not as root, with the same `env`.

#### Timeouts and failures

`timeout` (default 30 minutes) covers one item. When it runs out, Fluxion stops
the command and everything it started, and the item fails with exit code 124.
Stopping is the same sequence for every command: interrupted first (SIGINT, so
a package manager releases its lock), then SIGTERM, then SIGKILL, each given a
few seconds. An unprivileged command runs in a process group of its own, so
even a background job whose parent has already exited is found; a command run
through `sudo` is followed through the process tree, and what has become
root's is signalled through `sudo -n kill`. [privileges.md](privileges.md) has
the details.

The same process group means Ctrl-C at the terminal does not reach a running
unprivileged script directly: the first Ctrl-C lets the current item finish
and stops before the next, the second stops the running command the way a
timeout would, and a third exits at once.

It also means the script cannot read the terminal. One that tries — a `sudo`
of its own with no credential cached, `ssh` asking for a passphrase — is
stopped by the kernel; Fluxion ends it within seconds and the item fails with
exit code 149 and that explanation, rather than waiting out its timeout. A
`sudo` written in the script is seen beforehand and the password asked for
once, up front; `sudo: true` or `policy.requireSudo: true` covers one that is
not. See [privileges.md](privileges.md#a-prompt-nobody-saw-coming).

A failed item prints the command, its exit code and the last 20 lines it wrote,
with a count of what was left out. `apply --show-output` prints every line as it
arrives.

Items with `confirm` require `fluxion apply --yes`. Neither plain nor TUI
execution prompts for them. An `apply` without `--yes` that would run one is
refused before anything runs (exit 2), naming the items; one whose `confirm`
items are all done already — recorded, or their `creates` / `unless` holds —
or are outside the selected phases needs no `--yes`. dry-run, plan and
probe-only need no approval, and a dry run says of each such item that an
apply will want `--yes` for it.

A step that runs a single script may put the item's fields directly in `spec`
instead of using a one-element `scripts` list. With a `scripts` list, the
spec itself takes only the step's own fields — `shell` and `workingDir` as
defaults for every item, `exports`, `continueOnError`, `probeCommand` — and an
item field beside the list (`sudo`, `timeout`, `when`, `confirm`, …) is an
error: it would apply to none of the scripts. Guard the whole step with the
step's `when`, one level up.

### `commands`

```yaml
- name: git-defaults
  kind: commands
  spec:
    shell: /bin/bash            # default: /bin/bash
    workingDir: /tmp            # optional
    continueOnError: true       # default: true
    commands:
      - "git config --global init.defaultBranch main"
      - name: direct-command
        argv: [git, config, --global, pull.rebase, "false"]
    probeCommand: "git config --global --get init.defaultBranch | grep -q main"
```

A string command runs through the configured shell with `-lc`. A bare array, or
an object with `argv`, an array `run`, or `command` plus `args`, stays a direct
argv command. An object with a string `run` or `shellCommand` is a shell
command. The two stay distinct all the way down, so previews and redaction
reflect the real execution boundary.

An item says what to run once: two of `run`, `argv`, `command` and
`shellCommand` on one item are an error, and so is `args` beside anything but
`command` — append the arguments to the `argv` or `run` list instead.

An object item takes the same option fields as a `shell-scripts` item —
`name`, `shell`, `cwd` or `workingDir`, `env`, `sudo`, `allowedExitCodes`,
`creates`, `unless`, `confirm`, `timeout`, `timeoutSeconds` and `when` — with
the same meaning, including how `env` crosses `sudo`, what a timeout stops and
what a failure prints. They belong on the item: the step's own `spec` takes
only `shell`, `workingDir`, `commands`, `exports`, `continueOnError` and
`probeCommand`, so a `timeoutSeconds` beside `commands` is an unknown-field
error rather than a timeout that is quietly not applied. `exports` on the step
makes a tool the commands install visible to later steps.

A shell string runs in a login shell, so `/etc/profile` and your own profile are
read first. They are what later steps would see after a re-login, and they are
also a way for a broken rc file to break a command: use the `argv` form for
anything that should not depend on them.

Use `commands` for work that is genuinely imperative. Declare repositories and
keys with the typed repository and `gpg-key` kinds so their remote artifacts are
verified before anything privileged happens, and keep package installs in
package kinds so Fluxion can still isolate and report individual packages.

### `file-writes`

```yaml
- name: write-tool-config
  kind: file-writes
  spec:
    files:
      - name: tool-config
        destination: /etc/tool/tool.conf
        content: |
          enabled=true
        owner: root
        group: root
        mode: "0644"
      - name: local-copy
        destination: ~/.config/tool/local.conf
        source: files/tool/local.conf   # relative to this profile
```

Each item needs an absolute `destination` and exactly one of a string `content`
or a local `source`. A relative `source` is resolved against the profile's
directory, like every other local path, so a profile can ship beside its files.
`writes` is accepted as an alias for `files`.

`content` is interpolated like any other string, so a `${...}` meant for
whatever reads the file later has to be escaped as `$${...}` — see
[`spec.vars`](#specvars).

| Field | Default | |
|---|---|---|
| `mode` | keep / `0644` | Three or four octal digits, quoted or not: `0644`, `"0644"` and `644` are the same mode. |
| `owner`, `group` | keep | Name or numeric id. |
| `backup` | `false` | Keep the file being replaced as `<destination>.fluxion-bak`. |
| `name` | — | A label for the item in plans and logs. |
| `when` | — | A [condition](#conditions) for this one file. |

`mode`, `owner` and `group` describe the part of the file Fluxion manages. Left
out, an existing file keeps what it has — rewriting a `0600` file does not make
it `0644` — and a new file is created `0644`, owned by you where you can write
and by `root:root` under a root-owned directory. The `0644` default does not
depend on the umask, so the same profile writes the same file from any shell.

A file sudo reads as policy — `/etc/sudoers`, or anything in
`/etc/sudoers.d/` — is parsed by `visudo -cf` before it is written. Content
visudo rejects fails the item and nothing is written: one syntax error in any
of those files stops sudo from working at all, for you too. Give such a file
`mode: "0440"`.

Applying is a comparison first. A destination that already has the declared
content, and the declared mode and ownership where they are named, is not
opened for writing: same inode, same mtime. When only the mode or ownership is
off, only that is corrected. `status` and `diff` use the same comparison, so an
edited file reads `drifted: content differs`, a chmod-ed one
`drifted: mode is 0666, want 0644`, and the next `apply` puts it back. A file
only root can read is compared by digest through `sudo`; without a cached sudo
credential `status` reports it as unknown rather than guessing.

Missing parent directories are created — as you (`mkdir -p`) when the nearest
existing directory is yours, as `root:root 0755` when it is a root-owned
system directory.

There is no per-item `sudo`. Fluxion derives the privilege it needs from the
destination's directory: an unprivileged write when that directory is writable,
`sudo install` when it is a secure root-owned directory, and a refusal
otherwise. So an item cannot ask for a privileged write into a directory it can
already write, nor opt out of `sudo` for somewhere like `/etc`. Either way the
new file is staged beside the destination and renamed over it, so nothing ever
reads a half-written file; content on its way to a privileged destination
waits in a temporary file only you can read.

`backup: true` keeps one generation: the copy is overwritten the next time the
content changes, and it keeps the mode and owner of the file it copies.

The list has to hold at least one usable item. An empty list, or one whose every
item was rejected, is reported as an error rather than dropped from the plan.

### Delegated tools: `nerd-fonts`, `dotfiles-apply`, `binstaller-profile`

Three kinds hand their work to another program and that program's own config
file: fonts to [`nerd-fonts-installer`](https://github.com/worxbend/nerd-fonts-installer),
dotfiles to [`dotbot-go`](https://github.com/worxbend/dotbot-go), binaries to
[`binstaller`](https://github.com/worxbend/binstaller). Fluxion points at the
file you already maintain and never re-declares what is in it. What the three
share is described here once.

**The config is a path.** `config` (or `configPath`, an accepted alias) is a
path string. A relative path resolves against the profile's directory, not the
working directory; a leading `~` expands to your home. An inline object is a
validation error: the tool owns that schema, and the file is in its format,
not Fluxion's.

**Where the tool comes from.** In order: a copy already on `PATH`; Fluxion's
cache under `~/.cache/fluxion/tools/<tool>/<version>/`; a download of the
pinned GitHub release, verified against a SHA-256 held in Fluxion's own
catalog — not a sidecar served beside the release, which would prove nothing.
A copy on `PATH` is used as it is and never replaced, whatever its version;
`apply --show-output` prints `using <path> from PATH instead of the pinned
<tool> <version>` when that happens. `fluxion tools list` shows which of the
three applies on this machine.

If the tool has to be downloaded and GitHub cannot be reached, the step fails
with the URL, the reason, and the two ways out: `fluxion tools install <tool>`
once the network is back, or installing the tool yourself.

`installerVersion` is an assertion rather than a knob: Fluxion holds a digest
for exactly one release of each tool, so naming another is a validation error
that says which one it has. Omit it.

**`dry-run` shows the tool's own plan.** For these kinds a dry run executes
the tool's read-only mode and prints what it says, under the item:

| Kind | Preview command |
| --- | --- |
| `nerd-fonts` | `nerd-fonts-installer --config <file> --dry-run` |
| `dotfiles-apply` | `dotbot --config-file <file> --dry-run` |
| `binstaller-profile` | `binstaller plan --config <file> …` |

So the preview lists each family and where it is unpacked, each link — and
each existing file a force-link would remove — and each binary, with the
symlinks that need `sudo`. A plan the tool refuses (a link whose source does
not exist, an `only:` naming an unknown tool) fails the item, and `dry-run`
exits non-zero: the same config is about to be handed to the same tool for
real. If the tool is neither on `PATH` nor cached, the dry run downloads and
verifies it into a scratch directory that is removed when the command ends;
nothing is written under your home. If it cannot be fetched, the item shows
the command line and `no preview from <tool>: <reason>`, and the dry run does
not fail on that account. `fluxion plan` is static and shows only that the
step would run.

**`status`, `diff` and skipping.** Each kind has a probe that reads the same
plan and checks it against the filesystem:

| Kind | Installed when |
| --- | --- |
| `nerd-fonts` | every family's directory in the plan exists and is not empty |
| `dotfiles-apply` | dotbot's dry run, with `shell` directives left out, has nothing to do |
| `binstaller-profile` | every executable in the plan exists and is executable, and every symlink — local or `sudo` — points at its target |

A probe sees presence, not versions: binaries from an older revision of a
binstaller profile satisfy it. What covers that is the config digest. Fluxion
hashes the referenced file's bytes — and, for binstaller, `only`, `skip`,
`locked`, `lockFile` and the lock file's bytes — into state when the step succeeds, and a step whose
digest no longer matches its record runs again whatever the probe says. It
never parses the file to decide what runs.

When the tool cannot be asked — it cannot be downloaded, it rejects the
config, or it prints a plan Fluxion does not recognise — the item is `unknown`
with the reason, never `missing`. A `probeCommand` on the step replaces the
built-in probe entirely.

### `nerd-fonts`

```yaml
- name: nerd-fonts-install
  kind: nerd-fonts
  spec:
    config: ./nerd-fonts.yaml
```

```yaml
# nerd-fonts.yaml — the installer's format
release: v3.4.0
destination: ~/.local/share/fonts/NerdFonts
refresh_font_cache: true
families: [JetBrainsMono, Hack]
```

Each family is unpacked into its own directory under `destination`, and with
`refresh_font_cache: true` the installer runs `fc-cache` afterwards. If
`fc-cache` is not installed it says so and carries on, so put `fontconfig` in
an earlier packages step.

The step is one item, not one per family: the installer applies the config as
a whole, and re-running it downloads every family again, not only a missing
one. `release: latest` is accepted; Fluxion does not notice a new upstream
release, only a change to the file.

### `dotfiles-apply`

```yaml
- name: dotfiles
  kind: dotfiles-apply
  spec:
    configs:
      - ~/.dotfiles/install.conf.yaml        # shared
      - ~/.dotfiles/arch/install.conf.yaml   # overlay for this distribution
```

`config` names one Dotbot config; `configs` names several, applied in the
order written. Use one or the other. Each config is its own item — run,
probed and reported separately — and dotbot is invoked once per file, so each
resolves its link sources from its own directory. That is what lets an overlay
in a subdirectory link `./file` relative to itself. For an overlay that
depends on the host, use a second step with a `when`:

```yaml
- name: dotfiles-fedora
  kind: dotfiles-apply
  when:
    distribution: fedora
  spec:
    config: ~/.dotfiles/fedora/install.conf.yaml
```

Things worth knowing about dotbot-go, all visible in `fluxion dry-run`:

- With `force: true` a link replaces whatever is at its path. The dry run
  prints `Would remove ~/.zshrc` before `Would create symlink …` for every
  file that would be lost.
- `shell` directives run with `/bin/sh`, not your login shell. zsh-only
  syntax such as `for i in {1..9}; do; …; done` is a syntax error there, the
  command fails, dotbot exits 1 and the step fails — after the links have been
  made. The failure message quotes dotbot's `Command […] failed` lines.
- `shell` directives have no footprint, so the probe leaves them out. They
  run whenever dotbot runs for that config — the first time, and again after
  any edit to the file — and not when the item is skipped as already in place.
- `create` gives the directory it makes mode 0777 whatever the umask is
  (dotbot-go v0.4.2; the parents it creates on the way get 0755). Write the
  entry as a mapping with a `mode:` if that matters: `~/Downloads: {mode: 0755}`.

### `binstaller-profile`

Fluxion maps its own verbs onto binstaller's:

| Fluxion | binstaller |
| --- | --- |
| `dry-run`, `status`, `diff` | `plan` |
| `apply` | `apply` |

`plan` never installs anything, so a preview cannot touch the machine.

```yaml
- name: developer-binaries
  kind: binstaller-profile
  spec:
    config: ~/.config/binstaller/config.yaml
    only: [yazi, neovim]        # optional; empty means every tool in the profile
    skip: [zig]                 # optional
    locked: true                # optional; requires lockFile
    lockFile: ~/binstaller.lock.json
    continueOnError: false
```

`only` and `skip` are passed through as repeated `--only` / `--skip`, to the
plan and the apply alike, so the probe answers for exactly the tools the step
selects. `locked: true` requires `lockFile`, since a lock without a lock file
pins nothing; `lockFile` alone is passed through and binstaller ignores it.
Create the lock with `binstaller lock --config <file> --lock-file <file>`.

The step is one item for the whole profile, and binstaller has no notion of
"already installed": whenever the step runs, every selected tool is
downloaded and installed again. Skipping an unchanged, intact profile is the
probe's doing, not binstaller's.

**Symlinks that need root.** A `symlinks:` entry with `sudo: true` (under
`policy.allowSudoSymlinks: true`) makes binstaller run `sudo ln -sfn` itself.
The dry run lists them under `sudo risk`. This is binstaller's own `sudo`, not
one Fluxion issues: it uses the credential `sudo` already has cached, and when
there is none and no terminal to ask on it fails that tool with `sudo
credentials unavailable` and exits non-zero, which fails the step.

`fluxion lint` reads the profile best-effort and warns when it does not set
`spec.policy.mode: strict` or when an entry declares no checksum; `fluxion
doctor` checks the file exists.

### `user-groups`

```yaml
- name: container-groups
  kind: user-groups
  spec:
    groups: [docker, libvirt]
    user: bob                 # optional; default is the user running fluxion
    createMissing: false      # optional; groupadd -f before usermod
    logoutCheckpoint: true    # optional; see below
    checkpointMessage: "Log out so the new groups take effect."
    continueOnError: false
```

`usermod -aG` exits 0 while the *running session* still lacks the group —
`docker ps` keeps saying permission denied until the user logs out. Put the
step in a phase with `restartPolicy: prompt-logout` (see
[`restartPolicy`](#restartpolicy)) to have the run stop there and say so.
`logoutCheckpoint` and `checkpointMessage` are accepted for profiles that
already carry them, but nothing reads them yet: on their own they do not stop
the run.

The user is `user:` when given, the invoking user (`SUDO_USER`) when Fluxion
runs under sudo, and otherwise the account the process runs as, looked up by
uid — so it is right in a service, a cron job or `docker exec`, where neither
`USER` nor `LOGNAME` is set.

A member is left alone: the probe reads `id -nG <user>`, and `usermod -aG` for
a group the user is already in changes neither `/etc/group` nor
`/etc/gshadow`. A group that does not exist fails the item with
`group 'x' does not exist; install the package that provides it or set
createMissing: true` — nothing is created unless the profile asks.

Membership is append-only. There is no removal syntax, and `-docker` or
`!docker` are rejected rather than ignored: silently dropping a user out of a
group they depend on is a worse failure than having to run `gpasswd -d` by hand.

`createMissing` is off by default. The groups people want here (`docker`,
`libvirt`, `kvm`) are created by their own package, so a missing one usually
means a typo or a package that was not installed — and quietly creating a real
but useless group hides that.

`apply` does not run under `sudo` at all — see
[privileges.md](privileges.md#running-fluxion-as-root).

### `git-config`

```yaml
- name: git-identity
  kind: git-config
  spec:
    scope: global            # global | system | local
    entries:
      user.email: you@example.com
      user.name: your-name
      pull.rebase: "true"
```

Every key must be `section.key`; a bare key is rejected here because
`git config` would reject it too, and a config diagnostic is easier to read than
a runtime failure. Each key is set individually and probed with
`git config --get-all`, so `status` and `diff` report drift per key, with both
values: `drifted: is old@example.com, want you@example.com`. `system` scope
writes `/etc/gitconfig` and uses sudo.

A key has the one value the profile gives it. It is written with
`git config --replace-all`, so a key that had collected several values — a
hand edit, a tool that appends to `credential.helper` or `safe.directory` —
ends up with the declared one, and until then reads as
`drifted: has 2 values (…)`. There is no way to declare a key with several
values; write those with a `commands` step. An empty value (`core.pager: ""`)
is a value, and is satisfied once git has it.

`global` and `system` are read and written from `/`, not from the directory
Fluxion was started in: git looks for a repository even for those scopes, and
fails outright inside one whose `.git` is broken. `local` uses the current
directory, since that is the repository it means.

### `git-repo`

```yaml
- name: zsh-plugins
  kind: git-repo
  spec:
    repos:
      - url: https://github.com/tmux-plugins/tpm.git
        dest: ~/.tmux/plugins/tpm
        ref: 0123456789abcdef0123456789abcdef01234567
      - url: https://github.com/zsh-users/zsh-autosuggestions.git
        dest: ~/.oh-my-zsh/custom/plugins/zsh-autosuggestions
        depth: 1
        ref: 89abcdef0123456789abcdef0123456789abcdef
        submodules: false
```

`url`, `dest`, and `ref` are required per repository. A destination may use `~`;
a `${...}` token in it is resolved by the document's own interpolation before
the step sees it, so it must name a variable that exists rather than carrying a
shell-style default. Every URL must be HTTPS without user-info, query
parameters, or a fragment, and every `ref` must be a full immutable 40-hex
commit — a branch or tag can move, so it cannot pin a checkout.

The step ensures each destination is a checkout of that commit:

| At the destination | What apply does |
|---|---|
| nothing, or an empty directory | Clones: `git init` in a staging directory beside the destination, `git fetch [--depth N] origin <ref>`, `git checkout --detach FETCH_HEAD`, then a rename into place. Missing parent directories are created. A clone that fails is removed, so the next run starts clean. |
| a checkout of the same repository at `ref` | Nothing. |
| a clean checkout of the same repository at another commit | Fetches `ref` and detaches onto it. This is what applying a bumped `ref` does, and how a checkout made by hand or by an older script is adopted. Branches are left where they are, and untracked files are kept. |
| a repository with no commit yet (an interrupted clone) | Finishes it: fetch and checkout. |
| a checkout with uncommitted changes to tracked files, at another commit | Refuses: `… has uncommitted changes and is at 1ff3208, not 7bdb7ca; commit or stash them, then apply again`. |
| a clone whose `origin` is a different URL | Refuses, naming both URLs. A trailing `.git` or `/` is not a difference. |
| a directory holding anything else | Refuses: `… exists and is not a git repository`. |

`status` and `diff` report the same states: `drifted: at 1ff3208, want
7bdb7ca`, `drifted: origin is …`, `drifted: the clone was never finished`.

Fetching the commit itself, rather than a branch, keeps the pin reachable after
the upstream default branch has moved past a shallow `depth`. The legacy
`update` field is accepted only as `none`. Recursive submodule checkout allows
HTTPS only. Branches and tags are not accepted as `ref`: there is no "track
the latest" mode, because an apply that pulled whatever a branch held that day
could not be previewed, repeated or reported as drift.

Following upstream is a step you take, not one `apply` takes for you:

```bash
fluxion pin -c profile.yaml --upgrade           # which checkouts are behind their default branch?
fluxion pin -c profile.yaml --upgrade --write   # move the refs; the next apply moves the checkouts
```

See [`fluxion pin`](commands.md#pin).

### `systemd-unit`

```yaml
- name: services
  kind: systemd-unit
  spec:
    scope: system            # system (default) | user
    units:
      - docker.socket                                    # enable, leave running state alone
      - { name: docker, enabled: true, state: started }
      - { name: bluetooth, enabled: false, state: stopped }
      - { name: sshd, masked: true, state: stopped }
      - { name: cups, masked: false, enabled: true }     # lift a mask, then enable
```

A bare name is treated as a `.service`, and a bare string is a unit to enable and
leave in its current state. `scope: user` acts on your own manager
(`systemctl --user`) and uses no sudo.

| Field | Default | |
|---|---|---|
| `enabled` | `true` | `true` runs `systemctl enable`, `false` runs `systemctl disable`. It is a state to reach, not a switch for the step: a unit declared `enabled: false` that is enabled is disabled. |
| `state` | `unchanged` | `started`, `stopped`, or `unchanged`. |
| `masked` (alias `mask`) | unset | `true` masks the unit instead of enabling or disabling it. `false` unmasks it first. Unset leaves a mask somebody else put there alone — `enable` then fails and says the unit is masked. |

A unit cannot be both masked and enabled, or both masked and started: masking
is a refusal to start, so the pair is a contradiction rather than a precedence
question. Masking does not stop a unit that is already running; add
`state: stopped` for that.

The probe reads `systemctl is-enabled` by its output word rather than its exit
code, because several non-zero codes mean different things, and compares it
with the declaration in both directions: `status` reports
`drifted: disabled, want enabled`, `drifted: enabled, want disabled`,
`drifted: masked, want enabled`, and for the running state
`drifted: inactive, want started`. `static`, `indirect`, `generated`, and
`alias` units have no `[Install]` section and are reachable as a dependency, so
they count as satisfied for `enabled: true`.

**Where systemd is not running.** A container, a chroot and an image build
ship `systemctl` while something else is PID 1 (Fluxion checks
`/run/systemd/system`, as `sd_booted(3)` does; for `scope: user`, the user
manager's socket). There `enable`, `disable` and `mask` still work — they are
only symlinks — so Fluxion does them, and reports the part it cannot do:

```text
▸ docker.service ... ○ skipped: enabled, but not started: systemd is not running here
```

The phase does not fail, `status` judges such a unit by its enablement alone,
and the next apply on a booted machine starts it. When `systemctl` is absent
altogether the item is skipped.

### `system-setting`

```yaml
- name: clock-and-locale
  kind: system-setting
  spec:
    localRtc: false          # timedatectl set-local-rtc 0
    ntp: true                # timedatectl set-ntp true
    timezone: Europe/Warsaw  # timedatectl set-timezone
    hostname: workstation    # hostnamectl set-hostname
    locale:
      LANG: en_US.UTF-8      # localectl set-locale LANG=...
```

At least one setting must be present; a step that declares none is a
configuration mistake, not a no-op. Every setting has a built-in probe that
reads the current value back — `timedatectl show -p NTP|LocalRTC|Timezone`,
`hostnamectl --static`, and `localectl status` for each locale variable — so
`status` shows each setting as installed or, with both values,
`drifted: is UTC, want Europe/Warsaw`. No `probeCommand` is needed; one that is
declared takes precedence over the typed probe.

All three tools talk to services systemd starts on demand. Where systemd is
not running (a container, an image build) each setting is skipped with that
reason rather than failed, and `status` reports it unknown.

Two things a container cannot do even with systemd as PID 1, which is why the
end-to-end scenarios do not cover them: `ntp: true` (systemd-timesyncd refuses
to run in a container, so `NTP` stays `no`), and `hostname` under Docker (it
bind-mounts `/etc/hostname`).

### `system-update`

```yaml
- name: full-update
  kind: system-update
  spec:
    packageManager: zypper   # dnf | zypper | pacman | paru | yay | apt
    distUpgrade: true        # zypper dup / apt full-upgrade
    refreshOnly: false       # metadata only; not available with pacman
    timeout: PT2H            # ISO-8601 or 30m; default 2 hours
```

A system update runs on **every** `apply`, converged machine or not: that it
succeeded last week says nothing about what the mirrors have published since,
so it is never recorded as done.

`packageManager` is required and must own the whole system's packages — Cargo
and Flatpak each own a slice of it, so "upgrade everything" has no meaning for
them. `distUpgrade` and `refreshOnly` are mutually exclusive: one asks for the
largest possible upgrade and the other for none at all. `distUpgrade` is
required on rolling releases such as openSUSE Tumbleweed, where a plain `update`
is the wrong verb.

A system update is never "done": it is not recorded in state and runs on
every `apply`, and `status` shows it as installed with `runs on every apply`
rather than as something missing. To run it only when there is something to
upgrade, give the step a `probeCommand` that exits 0 when the system is
current — `probeCommand: "! checkupdates >/dev/null"` with `pacman-contrib`
installed, for example; the probe then decides like any other.

`dnf check-update` exits **100** when updates are available. That is a successful
outcome and is treated as one — otherwise a refresh step would fail on exactly
the machines that had something to install.

With `packageManager: pacman` (or `paru`/`yay`, which upgrade the repository
packages the same way) the step runs two commands:

```text
sudo pacman -Sy --needed --noconfirm archlinux-keyring cachyos-keyring
sudo pacman -Su --noconfirm
```

The first names whichever keyring packages the host has installed
(`archlinux-keyring`, `cachyos-keyring`, `chaotic-keyring`,
`endeavouros-keyring`, `manjaro-keyring`, `garuda-keyring`, `artix-keyring`,
`archlinuxarm-keyring`). On a system that has not been upgraded for a while,
new packages are signed with keys the installed keyring does not hold yet, and
a plain `pacman -Syu` stops at "signature is unknown trust" before it reaches
the keyring package that would have fixed it. Only a keyring package that a
configured repository still carries is named (`pacman -Qqn`); a host with none
gets a single `pacman -Syu --noconfirm`. If either command fails with
upgrades left pending, the pacman and AUR installs later in the run are
refused — see [pacman specifics](#pacman-specifics).

`refreshOnly: true` is a validation error for pacman: a refresh without the
upgrade is a partial upgrade. `distUpgrade` has no effect there, since
`pacman -Su` is already the full upgrade. `status` and `diff` report a pacman
`system-update` as missing while `pacman -Qu` lists an upgrade the local sync
databases know about.

### `gpg-key`

```yaml
- name: repository-keys
  kind: gpg-key
  spec:
    keys:
      - url: https://packages.microsoft.com/keys/microsoft.asc     # rpm --import
        fingerprint: BC528686B50D79E339D3721CEB3E94ADBE1229CF
      - url: https://download.docker.com/linux/debian/gpg          # apt keyring
        keyring: /etc/apt/keyrings/docker.gpg
        fingerprint: 9DC858229FC7DD38854AE2D88D81803C0EBFCD88
```

Omit `keyring` to import into the RPM database; supply it to write a dearmoured
key for an apt `signed-by` source.

Importing a key decides what the machine will trust to install software as root,
so URLs must be HTTPS without user-info or absolute `file:` URIs, and every key
requires its full 40-hex primary `fingerprint`. Fluxion downloads to a temporary
file, requires exactly one primary key with that fingerprint, and only then
installs the keyring or invokes `rpm --import`. Local `file:` sources and
existing keyrings must be regular, non-symlink files no larger than 16 MiB;
Fluxion stages a bounded copy before inspection and accepts an existing keyring
only when that copy still matches. A mismatch or unsafe file fails without
replacing anything or importing the download.

An RPM-imported key is tracked by its fingerprint and a keyring-backed key by
its absolute keyring path. A keyring-backed key is probed by reading the
installed keyring with `gpg --show-keys`, unprivileged: it counts as installed
only when the keyring holds exactly one primary key, the declared
`fingerprint`. A keyring at that path holding another key is reported as
missing, and an empty or absent one likewise; when gpg cannot read it, the
answer is unknown. Both the download check and the probe run gpg with a
private, throwaway `--homedir`, so they work on an account that has no
`~/.gnupg` yet and never read or write the user's own keyring. Query
parameters and fragments remain available to the
request but are excluded from plans, events, errors, and state.
`continueOnError: true` attempts the remaining keys, but a trust failure still
fails the step; the phase's `execution.continueOnError` then decides whether
later steps run.

Keyring destinations are normalized and confined to approved system key
directories and extensions; APT keyrings use `.gpg` or `.asc` beneath
`/etc/apt/keyrings` or `/usr/share/keyrings`.

### `tool-packages`

```yaml
- name: rust-tools
  kind: tool-packages
  spec:
    backend: cargo-binstall  # cargo-binstall | cargo | snap | pipx | uv-tool | npm-global | go-install
    packages:
      - eza
      - ripgrep
      - "bottom@0.10.2"      # name@version pins
      - name: bat
        version: "0.24.0"
    continueOnError: true    # default: true
```

Prefer `cargo-binstall` over `cargo`: it fetches prebuilt binaries instead of
compiling from source. Items are bare names, `name@version` strings, or objects
with `name` and an optional `version`; a scoped npm name keeps its leading `@`
because the split is at the last one.

Each package installs in its own process, so one yanked crate does not block the
other nineteen. The backend has to be installed: on `PATH`, or in one of the
per-user directories an earlier step of the same run installs into
(`~/.cargo/bin`, `~/.local/bin`, … — see
[What later steps can see](#what-later-steps-can-see)). When it is not, the step
fails with a message saying so rather than a confusing command-not-found. Package names must be
registry identifiers valid for the backend — local paths, URLs, direct
references, and option-shaped names are rejected.

Packages installed by the `cargo-binstall` and `cargo` backends have a built-in
probe: cargo-binstall records what it installs in cargo's own install list, so
both are looked up in `cargo install --list`. A listed crate is installed, with
the version the listing shows; a pinned crate at another version counts as
missing (a plain or partial pin such as `0.10.2` or `0.10` is compared, a
requirement with an operator such as `^0.10` is not). The `cargo` asked is the
one on `PATH`, else the one rustup installs into `$CARGO_HOME/bin`
(`~/.cargo/bin` when unset), so a shell that has not sourced `~/.cargo/env` still
gets an answer; with neither, the answer is unknown. The other backends have no built-in probe: their items
run once and are then skipped on the record of that run (`status` shows them
as applied, from state) unless the step has a `probeCommand`, which then
answers for every package in the step. The record includes the version pin:
move `cowsay@5.0` to `cowsay@6.0` and that package is installed again at the
new version (`pipx install --force` for pipx, which otherwise leaves an
installed package alone). The exception is `snap`, where `snap install` does
not move an installed snap to another channel: run `snap refresh --channel`
yourself.

### `toolchain`

Runs an upstream installer script — the thing a README tells you to pipe from
`curl` into `sh` — after checking it is the script you reviewed.

```yaml
- name: rustup
  kind: toolchain
  spec:
    kind: RUSTUP             # RUSTUP | SDKMAN | NVM | JULIAUP | GENERIC
    installScriptUrl: https://sh.rustup.rs
    sha256: 6c30b75a75b28a96fd913a037c8581b580080b6ee9b8169a3c0feb1af7fe8caf
    installArgs: ["--profile", "minimal", "--no-modify-path"]
```

| Field | Default | |
|---|---|---|
| `kind` | required | The installer family; see the table below. Unrelated to the step's own `kind: toolchain`. |
| `installScriptUrl` | required | HTTPS. `installScript` is accepted as an alias. |
| `sha256` | required | Of the exact bytes served. `fluxion pin` computes and refreshes it. |
| `installArgs` | `[]` | Passed to the script. |
| `env` | `{}` | Variables for the installer, on top of the kind's own. Same form as `shell-scripts`. |
| `shell` | per kind | `sh`, `bash` or `zsh`: what runs the script. |
| `creates` | per kind | A path that exists once the installer has run. This is the step's probe. |
| `exports` | per kind | See [What later steps can see](#what-later-steps-can-see). |
| `timeout` | `15m` | |
| `postInstallEnvSource` | | Older spelling of one `exports.source` entry. |
| `continueOnError` | `true` | |

What each kind knows, so the profile does not have to say it:

| `kind` | Runs with | Adds | Installs to (and tells the installer so) | Installed when this exists |
|---|---|---|---|---|
| `RUSTUP` | `sh` | `-y` | `CARGO_HOME=~/.cargo`, `RUSTUP_HOME=~/.rustup` | `~/.cargo/bin/rustup` |
| `SDKMAN` | `bash` | | `SDKMAN_DIR=~/.sdkman` | `~/.sdkman/bin/sdkman-init.sh` |
| `NVM` | `bash` | | `NVM_DIR=~/.nvm` | `~/.nvm/nvm.sh` |
| `JULIAUP` | `sh` | `--yes` | | `~/.juliaup/bin/juliaup` |
| `GENERIC` | `sh` | | | whatever `creates` names |

The installer runs with stdin closed, so the flag in the "Adds" column is added
when `installArgs` leaves it out: without it the installer would stop at its
first question. A `GENERIC` installer that asks questions needs its own
non-interactive flag in `installArgs`.

A `GENERIC` step without `creates` or a `probeCommand` can never be seen to be
installed, and runs on every apply.

The installer may be up to 512 MiB. Most are a few kilobytes, but a
self-extracting one carries its payload behind the shell header — Miniforge's
is 130 MB — and it is fetched, checked against `sha256` and run like any other:

```yaml
- name: miniforge
  kind: toolchain
  spec:
    kind: GENERIC
    installScriptUrl: https://github.com/conda-forge/miniforge/releases/download/26.11.0-0/Miniforge3-26.11.0-0-Linux-x86_64.sh
    sha256: 40056e9f80834988db372dd68fe3c62d1dde98ea1d83d47c68e3850e64d188d7
    shell: bash
    installArgs: [-b, -p, "${HOME}/.miniforge3"]   # -b: accept the licence, ask nothing
    creates: ~/.miniforge3/bin/conda
```

What the toolchain installs is on `PATH` for the following steps of the same
run. `--no-modify-path` (rustup) or `?rcupdate=false` (SDKMAN) keep the
installer out of your shell startup files without changing that.

#### Pins, and what to do when one breaks

`sha256` is required and updates are fail-closed on purpose: when upstream
changes the script, the run stops instead of executing bytes nobody reviewed.

```
✘ failed (exit 1)
  the script at https://sh.rustup.rs is not the one this profile pinned
    pinned sha256: 6c30b75a…
    served sha256: ebecdaf4…
  Nothing was run. Read what changed, then re-pin with: fluxion pin --write
```

The workflow, start to finish:

```bash
fluxion pin https://sh.rustup.rs        # a new step: print the digest to paste
fluxion pin -c profile.yaml             # has anything changed upstream? exit 10 if so
fluxion pin -c profile.yaml --write     # after reading the change: rewrite the digests
```

A new step can also be written with a placeholder — a quoted string of 64
zeros — and filled in by `fluxion pin --write`. See
[`fluxion pin`](commands.md#pin).

Mutable URLs (`https://sh.rustup.rs`, `https://get.sdkman.io`) change whenever
upstream releases. Where the project publishes the installer in a tagged
repository, pinning the URL to the tag means the digest never moves until you
move the tag:

```yaml
installScriptUrl: https://raw.githubusercontent.com/rust-lang/rustup/1.28.2/rustup-init.sh
installScriptUrl: https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh
installScriptUrl: https://raw.githubusercontent.com/cargo-bins/cargo-binstall/v1.31.0/install-from-binstall-release.sh
```

On Arch and CachyOS many of these tools are also ordinary packages (`rustup`,
`go`, `uv`, `starship`, `pnpm`, `helm`, `kustomize`, `cargo-binstall`,
`python-poetry`, `pyenv`). A `pacman-packages` entry needs no pin at all and is
updated with the system; prefer it where the packaged version is good enough.

### `oh-my-zsh`

```yaml
- name: oh-my-zsh
  kind: oh-my-zsh
  spec:
    revision: c5ba74cf02cce4c342153f79089100194f30940f
    sha256: 95118b50d062198597e2b73d3a57b609fd95ca68cdc86faf4460d955f0172b61
    installDir: ~/.oh-my-zsh    # default
    keepZshrc: true             # default
    customDir: ~/.oh-my-zsh/custom   # default: <installDir>/custom
    plugins:
      - url: https://github.com/zsh-users/zsh-autosuggestions
        ref: 85919cd1ffa7d2d5412f6d3fe437ebdbeeec4fc5
      - name: zsh-syntax-highlighting      # default: the last part of the URL
        url: https://github.com/zsh-users/zsh-syntax-highlighting.git
        ref: 0c549153c86faeac6078497c9c34a4abb11da001
    themes:
      - url: https://github.com/romkatv/powerlevel10k
        ref: 36f3045d69d1ba402db09d09eb12b42eebe0fa3b
```

`revision` must be a full 40-character commit, not `master`, a branch, or a
mutable tag — anything that can move would make the digest meaningless.
`sha256` verifies that revision's `tools/install.sh` before it runs. What the
pin covers is the installer: the checkout it makes is the tip of upstream's
`master`, because Oh My Zsh updates itself from that branch.

`zsh` and `git` must already be installed; put the step after the packages.

The installer is run so that it leaves your decisions alone:

- **`~/.zshrc` is kept** when one exists (`KEEP_ZSHRC=yes`), including a symlink
  your dotfiles made. Without this the installer renames it to
  `~/.zshrc.pre-oh-my-zsh` and writes its template. `keepZshrc: false` asks for
  the template. With no `~/.zshrc` at all, the template is written either way.
- **The login shell is not changed** (`CHSH=no`) and no shell is started
  (`RUNZSH=no`). Use `default-shell` for the first.
- **An existing install is left alone.** The step is done when
  `<installDir>/oh-my-zsh.sh` exists, and a second apply skips it.

`plugins` and `themes` are git repositories cloned into `<customDir>/plugins/`
and `<customDir>/themes/`, each at an exact commit — a plugin is code every
shell you open sources. Each is its own item, keyed by its directory:

- a directory that does not exist is cloned at `ref`;
- a clean checkout of the same repository at another commit — the usual state
  of a machine set up by hand with `git clone` — is moved to `ref`;
- a checkout with local changes, or of a different repository, is left alone
  and the item fails saying which, and what to do.

Fluxion clones them; turning them on is still your `~/.zshrc`'s
`plugins=(…)` and `ZSH_THEME=`. Set `customDir` when that file moves
`ZSH_CUSTOM`.

`fluxion pin -c profile.yaml --upgrade` moves `revision`, its `sha256` and
every `ref` to what upstream's default branch is at now; add `--write` to save
them.

tmux's plugin manager is the same shape with different kinds: `git-repo` for
`~/.tmux/plugins/tpm`, then a `commands` item running
`~/.tmux/plugins/tpm/bin/install_plugins` with a `creates:` for one of the
plugin directories.

### `default-shell`

```yaml
- name: zsh-default
  kind: default-shell
  spec:
    shell: /usr/bin/zsh         # `shellPath` is accepted as an alias
```

The shell must be an absolute path to an executable that `/etc/shells` lists.
`chsh` run by root only warns about an unlisted shell and changes it anyway,
which leaves an account that display managers and `su` may refuse, so Fluxion
checks first and fails the item without touching the account. Installing a
shell's package is what lists it; on Arch `zsh` lists both `/bin/zsh` and
`/usr/bin/zsh`.

Live execution runs `sudo chsh -s <shell> <target-user>` — through sudo and
naming the user, because plain `chsh` asks for the user's password on the
terminal. The target user is resolved as for [`user-groups`](#user-groups).

The built-in probe reads the account's shell with `getent passwd`, so
`status` reports `drifted: is /bin/bash, want /usr/bin/zsh`, and a
`probeCommand` is not needed. The same file reached through a symlinked
directory counts as the same shell (`/bin/zsh` and `/usr/bin/zsh` where `/bin`
links to `/usr/bin`); a different name does not, even when one is a link to
the other, as `sh` is to `bash`.

### Repository kinds

The four repository kinds and `flatpak-remote` share one trust contract. Every
source URI must be HTTPS without user-info, including the URI embedded in an APT
`deb` or `deb-src` line. A declared key URL requires a SHA-256 `checksum` over
the exact remote response bytes, and a checksum without its key URL is refused
too: a key URL with no digest means "trust whatever this host serves today to
decide what my machine installs as root", which is the decision these kinds
exist to avoid.

Verification completes before any privileged key, repository, or configuration
mutation, and only the verified local file crosses that boundary. A repository
`baseUrl` is transport-validated but is not itself a finite checksum subject.

#### `apt-repository`

```yaml
- name: docker
  kind: apt-repository
  spec:
    source: deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian bookworm stable
    sourceList: /etc/apt/sources.list.d/docker.list  # default: /etc/apt/sources.list.d/<name>.list
    signingKeyUrl: https://download.docker.com/linux/debian/gpg
    keyring: /etc/apt/keyrings/docker.gpg            # default when signingKeyUrl is set
    checksum:
      algorithm: sha256
      value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

Fluxion downloads and verifies the declared key without privileges, dearmors it
without privileges, then uses structured `sudo install` commands for the keyring
and source list before running `sudo apt-get update`. Plans, `dry-run`,
`status`, `diff`, and `explain` use the source-list path as the item key.

The probe reads the source list back: it counts as installed only when the file
holds exactly the declared `source` line and, when `signingKeyUrl` is set, the
`keyring` exists and is not empty. A file at the same path with any other
content — a vendor package's own line, a hand-written one signed by another
keyring — is reported as missing, so `status` shows the drift and a run that
probes the item — every `apply` but a `--force`d one — rewrites it with the
declared source and keyring.

Source options are restricted to `arch` and exactly one `signed-by`, and
`signed-by` must match the absolute `keyring` path — otherwise the profile
documents one trust root and installs another. Trust-bypass syntax such as
`trusted` and `allow-insecure` is rejected. `sourceList` is confined to direct
`.list` files in `/etc/apt/sources.list.d`; keyrings are normalized and confined
to `.gpg` or `.asc` files in `/etc/apt/keyrings` or `/usr/share/keyrings`.
Validation fails when the target OS is not Debian or Ubuntu.

#### `rpm-repository`

```yaml
- name: docker
  kind: rpm-repository
  spec:
    id: docker                             # default: the step name
    baseUrl: https://download.docker.com/linux/fedora/$releasever/$basearch/stable
    repoFile: /etc/yum.repos.d/docker.repo # default: /etc/yum.repos.d/<name>.repo
    gpgKeyUrl: https://download.docker.com/linux/fedora/gpg
    enabled: true                          # default: true
    gpgCheck: true                         # default: true
    checksum:
      algorithm: sha256
      value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

The key is verified and parsed without privileges, then the local key and an
auditable `.repo` file are installed with structured `sudo install` commands and
metadata is refreshed with `sudo dnf makecache --refresh`. The generated
repository refers to the installed local key, never the remote URL. The repo file
path is the item key. An enabled repository may not disable `gpgCheck`, and
`gpgCheck` requires a key URL. `repoFile` must be a direct `.repo` file in
`/etc/yum.repos.d`.

#### `zypper-repository`

```yaml
- name: packman
  kind: zypper-repository
  spec:
    id: packman                             # default: the step name
    baseUrl: https://ftp.gwdg.de/pub/linux/misc/packman/suse/openSUSE_Tumbleweed/
    repoFile: /etc/zypp/repos.d/packman.repo # default: /etc/zypp/repos.d/<name>.repo
    gpgKeyUrl: https://ftp.gwdg.de/pub/linux/misc/packman/suse/gpg-pubkey.asc
    enabled: true
    gpgCheck: true
    autoRefresh: true
    checksum:
      algorithm: sha256
      value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

Behaves like `rpm-repository`, with `autoRefresh` emitted as `autorefresh=1` or
`autorefresh=0`. `repoFile` is confined to direct `.repo` children of
`/etc/zypp/repos.d`.

#### `pacman-repository`

```yaml
- name: chaotic-aur
  kind: pacman-repository
  spec:
    repository: chaotic-aur                  # default: the step name
    server: https://cdn-mirror.chaotic.cx/$repo/$arch
    include: /etc/pacman.d/chaotic-mirrorlist
    sigLevel: Required DatabaseOptional      # default: inherit pacman.conf's
    enabled: true                            # default: true
    signingKey:
      fingerprint: 0123456789ABCDEF0123456789ABCDEF01234567   # required
      keyserver: keyserver.ubuntu.com        # optional
      url: https://example.org/key.asc       # optional, instead of a keyserver
    config: /etc/pacman.conf                 # default and only accepted value
```

The step makes one section of `/etc/pacman.conf` say what the profile says, and
changes nothing else in the file. The repository name is the item key.

**What is written.** An enabled repository becomes

```ini
[chaotic-aur]
SigLevel = Required DatabaseOptional
Server = https://cdn-mirror.chaotic.cx/$repo/$arch
Include = /etc/pacman.d/chaotic-mirrorlist
```

with only the lines the profile declares. A repository that is not in the file
is appended at the end, the lowest priority. One that is already there — found
the way pacman reads the file, so `[cachyos-v3] ` with a trailing space is the
same section as `[cachyos-v3]` — is rewritten where it stands when its
`SigLevel`, `Server` and `Include` differ from the declared ones, and left
alone, byte for byte, when they do not. Comments, options, other repositories
and their order are never touched.

**`enabled: false`** means the repository must not be configured. An existing
section is removed; nothing is written for one that is not there. No `server`
is needed.

**How the file is replaced.** The new content is staged beside the file as
`/etc/pacman.conf.fluxion-new` and checked with pacman's own reader
(`pacman-conf --config`): it has to parse, list the repository exactly once,
and give an enabled repository at least one server. Only then is the current
file copied to `/etc/pacman.conf.fluxion-backup` and the staged one renamed
over it — one atomic rename, so pacman never reads a half-written file. If the
check fails, `/etc/pacman.conf` is not touched.

**Synchronising.** After adding or changing an enabled repository Fluxion
refreshes and upgrades (`pacman -Syu`, keyrings first as `system-update` does
it): the new database has to be fetched before
anything can be installed from it, and refreshing without upgrading
(`pacman -Sy`) would be a partial upgrade. If pacman cannot synchronise with
the repository configured — an unreachable server, a signature it does not
trust — the backup is put back and the step fails, because a repository pacman
cannot use fails every later sync of every repository. If the sync succeeds
and only the upgrade after it fails, the repository stays, the step fails
with pacman's output, and later pacman installs in the run are refused until
the upgrade goes through. A step that had nothing to change runs no pacman at all.

A section is not the whole of it: pacman can install nothing from a repository
until it has fetched its database. A repository whose section is in place but
which has no `<name>.db` under pacman's `sync` directory (`DBPath`, by default
`/var/lib/pacman`) — a run was stopped, or its upgrade failed, between the two —
shows in `status` as `drifted: configured, but pacman has no database for it
yet`, and the next apply synchronises (`pacman -Syu`) without writing
`pacman.conf` again.

**`signingKey`** makes pacman trust the key the repository signs with, before
the section is written. The 40-hex `fingerprint` is required. With `url`
(`https://`, or `file:` for a key on this machine) the file is read without
importing it, must hold exactly that fingerprint, and is added with
`pacman-key --add`; otherwise the fingerprint is fetched with
`pacman-key --recv-keys`, from `keyserver` when one is given. Either way the
key is then signed locally with `pacman-key --lsign-key`. A key pacman already
trusts is left alone.

**`server`** is `https://` without user-info, or `file://` followed by an
absolute path for a repository on this machine. pacman's own `$repo` and
`$arch` are passed through as written. An enabled repository needs a `server`,
an `include`, or both; `include` must be a file directly under `/etc/pacman.d`.

**`sigLevel`** accepts only pacman's documented tokens. It is a fold rather than
a set — later tokens override earlier ones, and `Package`/`Database` prefixes
scope an override to one side. For an enabled repository reached over the
network the *package* side must end up `Required` and `TrustedOnly`, which is
also what a repository with no `sigLevel` inherits, so `Optional`, `Never` and
`TrustAll` are refused unless they are scoped to the database. The database
side is yours to choose: Arch, CachyOS and most third-party repositories
publish unsigned databases, and `Required DatabaseOptional` is what their own
`pacman.conf` uses. A `file://` repository may use any policy, including
`Optional TrustAll` for unsigned local builds.

Validation also fails when the profile's target is not an Arch-family
distribution, and when the repository is named `options`.

#### `flatpak-remote`

```yaml
- name: flathub
  kind: flatpak-remote
  spec:
    remote: flathub               # required
    url: https://flathub.org/repo/flathub.flatpakrepo  # required
    scope: system                 # system | user; default system
    checksum:
      algorithm: sha256
      value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

The descriptor is verified and only its local path is passed to
`flatpak remote-add --if-not-exists`; the URL never reaches Flatpak. The
checksum is not optional here, unlike the other repository kinds, because the
descriptor is what tells Flatpak which keys to trust. The remote name is the
item key.

`scope` chooses the installation, as it does for
[`flatpak-packages`](#flatpak-packages), and the two have to agree for a step
to install from the remote:

| `scope` | Command |
|---|---|
| `system` | `sudo flatpak remote-add --system --if-not-exists NAME FILE` |
| `user` | `flatpak remote-add --user --if-not-exists NAME FILE` |

`system: true | false` is the old spelling of the same field and is still read;
`scope` wins, and the two contradicting each other is an error.

The probe looks for the name in that installation only
(`flatpak remotes --system|--user`). A remote that already exists under the
name is left as it is, whatever it points at. On Arch and CachyOS the `flatpak`
package configures no remote at all — installing it leaves
`flatpak remotes --system` empty — so a profile that installs from Flathub has
to declare it under `spec.sources.flatpak`; without the entry the first
install fails with `Remote "flathub" not found`.

---

## Control kinds

Control kinds describe an interaction rather than an installation, so their
`spec` may be omitted entirely.

### `interrupt`

```yaml
- name: relogin
  kind: interrupt
  spec:
    message: Log out and back in before continuing.
    instructions:
      - Reopen a terminal.
      - Run the resume command printed by Fluxion.
    exitCode: 75                 # default: 75, between 0 and 255
```

Stops the run so you can do what only you can — log out, reboot — and prints
`message`, each of the `instructions` on a line of its own, and the command
that carries on (`Resume with: fluxion apply -c …`). After the terminal UI
they are printed once the screen has closed.

A checkpoint stops a run **once**. Reaching it is recorded in state
(`passedCheckpoints`), so the next `apply` skips what is already done, walks
past the checkpoint, and runs the steps after it — the rest of its own phase
and the phases behind. `fluxion state forget --item <step name>` arms it
again; a machine with no state for the profile stops at it the first time,
like any other.

A checkpoint is only passed by a run in which nothing failed — the run that
exits with `exitCode`:

- If an earlier step of the same phase failed, the run does not stop at the
  checkpoint: the phase fails there and `apply` exits 5.
- If something failed in an earlier phase and was tolerated, the run still
  stops at the checkpoint and prints its message, but exits 5 and says the
  checkpoint is not counted as passed. Nothing behind it runs.

Either way the checkpoint is still ahead once the failure is fixed, and the
next clean run stops at it with `exitCode`.

A `when` on the step is honoured like on any other: a checkpoint guarded with
`when: {commandExists: docker}` is skipped on a machine without docker,
neither stopping the run nor being used up, and `plan` shows it as skipped.

A dry run describes the checkpoint and carries on to describe what follows it.

`resumeFrom` (`next` | `current`) is still accepted so existing profiles load,
and has no effect: both spellings now mean what is described above.

### `shell-reload`

```yaml
- name: reload-zsh
  kind: shell-reload
  description: "Pick up the toolchains installed above"
  spec:
    shell: zsh                   # zsh | bash | sh
```

Use this when an earlier step writes shell startup files and you want the run to
fail if a login shell no longer starts cleanly. It checks; it does not change
what later steps see. For that, see
[What later steps can see](#what-later-steps-can-see).

### `assert`

```yaml
- name: secure-boot-disabled
  kind: assert
  spec:
    command: "mokutil --sb-state | grep -qi disabled"
    message: "Disable Secure Boot before installing this graphics stack."
    shell: /bin/bash             # optional, default: /bin/bash
    workingDir: /tmp             # optional
```

The command runs with `<shell> -lc`. Exit code `0` passes. Any other exit fails
the step and stops the phase unless the phase allows continuation. A profile
that supplies its own `message` is telling the user how to fix the machine,
which is the point.

An assert runs on every apply, converged or not. Its
pass is never written to state, and a phase that holds an assert is never
skipped as already complete — the other steps in that phase are still skipped
item by item from state or their probes. A guard that stops holding fails the
next run rather than passing on the strength of the last one.

`status`, `diff` and `explain` run the check too — an assert promises not to
change the host — and report a failing one as missing with its `message`.
Write the command as a read-only check for that reason.

### `manual`

```yaml
- name: github-login
  kind: manual
  spec:
    message: "Run `gh auth login`, then continue."
    probeCommand: "gh auth status"
```

Manual steps print their message in plain CLI output. With a `probeCommand`,
Fluxion runs it with `/bin/bash -lc`; exit code `0` marks the checkpoint complete
and persists it. Without one the step fails with the message so the user can do
the work and resume — and `validate` warns, because a manual step with no probe
can never be marked complete.

---

## Validation rules

Every diagnostic names the config path that caused it and the line and column
it is written at, and all of them are reported at once, so a profile with
five mistakes takes one run to fix.

- A field Fluxion does not know is an error, at every level, as is a value of
  the wrong type or a key declared twice. See [Strictness](#strictness).
- A `when` block must be fully understood: no unknown matcher, no matcher
  without a value, no word outside a closed vocabulary.
- Steps, phases and source entries this host skips are validated like the rest.
- `apiVersion` and `kind` must be present and exact.
- `metadata.name` must not be blank or contain spaces.
- `spec.target.os.distribution`, when `spec.target` is given, must be a
  supported value. With no `spec.target`, the host's distribution must be one
  Fluxion knows.
- Exactly one `WorkstationProfile` among the documents read; overlay names are
  unique; an overlay patches only steps that exist and never changes a kind.
  See [What is refused](#what-is-refused).
- A step, an overlay or a phase that is skipped — by `when`, or by
  `enabled: false` — is validated like the rest.
- `spec.phases` (or `spec.steps`) needs at least one phase, and each phase at
  least one step.
- Phase names are unique across the profile.
- `dependsOn` must name declared phases and must not form a cycle.
- Step names are unique across the whole profile, generated ones included.
- A package may not be installed by one selected step and removed by another.
- Every step `kind` must be in the kind table.
- `spec` is required by every kind except the Control ones.
- A package kind must match the target distribution, unless the step or its
  phase is guarded by a `when` on `distribution` or `os`.
- Every `${...}` outside a shell expression must resolve.
- Package names must not be blank, option-shaped, or contain shell
  metacharacters.
- Every remote URL must be HTTPS without user-info.
- A remote script, a signing key, and a Flatpak descriptor each require their
  digest.
- A delegated installer's `config` must be a path, never an inline object: the
  tool that reads it owns that schema.
- `installerVersion`, where a kind accepts it, must name the release Fluxion
  holds a verified digest for.
- A `shell-scripts` item declares exactly one of `script`, `url` or `content`,
  and `shell` is one of `bash`, `sh`, `zsh`.

---

## Editor support

`fluxion schema` prints a JSON Schema for profile files. It is generated from
the same field tables the strict parser enforces, so an editor completes and
flags exactly the keys `fluxion validate` accepts and rejects — including the
shorthand forms, `spec.include`, and `ProfileOverlay` documents. The copy for
this release is committed at `schema/fluxion.v1alpha1.schema.json`.

With [yaml-language-server](https://github.com/redhat-developer/yaml-language-server)
(the YAML support in VS Code, Neovim, Helix, Zed and others), put a modeline on
the first line of each profile file:

```text
# yaml-language-server: $schema=https://raw.githubusercontent.com/worxbend/fluxion.cr/main/schema/fluxion.v1alpha1.schema.json
```

or, to match the binary you actually have installed, write the schema out once
and point at the local file:

```bash
fluxion schema > ~/.config/fluxion/fluxion.schema.json
```

```text
# yaml-language-server: $schema=./fluxion.schema.json
```

The schema checks structure: which keys exist where, and the shape of each
value. It is deliberately no stricter than that. Which fields are required,
what a value may be (a known distribution, an HTTPS URL, an octal mode), and
everything that depends on the host or on other documents — `when`, overlays,
duplicate names — is `fluxion validate`'s job, and `validate` remains the
authority.

---

## Dry-run and safety guarantees

`fluxion dry-run` and `fluxion apply --dry-run` render selected, skipped, and
source-setup work without mutating anything:

- Dry-run does not install packages, write files, download binaries, add remotes
  or repositories, save interrupt state, or run shell commands.
- Package, Flatpak, Cargo, and SDKMAN items are attempted independently within a
  step.
- A source setup runs just before the first package step that needs it; when
  it fails, the steps that install from it are reported as failed without
  running.
- Sensitive environment values, sudo input, bearer tokens, URL credentials, and
  password-like text are redacted from rendered commands, events, failure text,
  and TUI state.
- Shell strings and direct argv commands stay distinct, so previews and
  redaction reflect the real execution boundary.
- File writes, downloads, and privileged operations are represented by typed
  kinds rather than hidden imperative setup wherever a kind exists for them.

---

## Full example

```yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: fedora-workstation
  labels:
    distro: fedora
spec:
  target:
    os:
      distribution: fedora
      release: "44"

  policy:
    continueOnError: true
    requireSudo: true

  vars:
    binDir: ${HOME}/.local/bin

  sources:
    flatpak:
      - name: flathub
        kind: flatpak-remote
        spec:
          remote: flathub
          url: https://flathub.org/repo/flathub.flatpakrepo
          checksum:
            algorithm: sha256
            value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef

  phases:
    - name: system-foundation
      description: "The handful of things everything else assumes"
      steps:
        - name: core-cli-tools
          kind: dnf-packages
          spec:
            continueOnError: true
            packages: [git, curl, neovim]

    - name: development
      dependsOn: [system-foundation]
      steps:
        - name: dev-tools
          kind: dnf-packages
          spec:
            packages: [java-21-openjdk-devel, golang]

        - name: git-defaults
          kind: commands
          spec:
            commands:
              - "git config --global init.defaultBranch main"
            probeCommand: "git config --global --get init.defaultBranch | grep -q main"

        - name: github-login
          kind: manual
          spec:
            message: "Run `gh auth login`, then continue."
            probeCommand: "gh auth status"

    - name: shell
      dependsOn: [system-foundation]
      restartPolicy:
        type: prompt-logout
        message: "Log out and back in, then re-run fluxion."
      steps:
        - name: shell-tools
          kind: dnf-packages
          spec:
            packages: [zsh]

        - name: zsh-default
          kind: default-shell
          spec:
            shell: /bin/zsh
            probeCommand: "getent passwd $USER | cut -d: -f7 | grep -q zsh"

    - name: desktop-apps
      dependsOn: [system-foundation]
      when:
        commandExists: flatpak
      steps:
        - name: desktop-flatpaks
          kind: flatpak-packages
          spec:
            remote: flathub
            apps:
              - com.spotify.Client
              - org.telegram.desktop
```
