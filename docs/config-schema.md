# Config schema reference

A Fluxion profile is a single YAML document: a `WorkstationProfile` manifest
with an `apiVersion`/`kind` header, a target, and a list of phases. Save it as
`~/.config/fluxion/default.yaml`, which is what every command reads when `-c`
is not given, or pass any other path with `-c`.

```yaml
apiVersion: initkit.io/v1alpha1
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

The accepted `apiVersion` is `initkit.io/v1alpha1`, kept as a compatibility
identifier. Fluxion is the product and the command name: `fluxion validate`,
`fluxion plan`, `fluxion dry-run`, and `fluxion apply` all read this document.

---

## Top-level fields

| Field | Required | Description |
|---|---:|---|
| `apiVersion` | yes | Must be `initkit.io/v1alpha1`. |
| `kind` | yes | Must be `WorkstationProfile`. |
| `metadata.name` | yes | Profile identity, used for state, reporting, and resume checks. Must not be blank or contain spaces. |
| `metadata.labels` | no | Free-form string map. Accepted for your own bookkeeping; Fluxion does not read it. |
| `spec.target` | yes | Declared target OS. |
| `spec.policy` | no | Profile-level execution defaults. |
| `spec.vars` | no | String variables available to `${...}` interpolation. |
| `spec.sources` | no | Repository and Flatpak remote declarations run as a prelude. |
| `spec.phases` | yes | The phase DAG. At least one phase, each with at least one step. |

The header is the only version signal, and it is checked before anything else. A
document that is empty, is not a mapping, or carries neither `apiVersion` nor
`kind` is refused with a single message naming the header it expected: it is not
a profile at all, and every field-level complaint after that would be noise.

A profile is also refused if it is larger than 8 MiB, is not a regular file,
or holds more than one YAML document — everything after a second `---` would
otherwise be silently ignored.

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
  The diagnostic names the exact path and, when the key is close to a real
  one, the spelling that was probably meant:

  ```text
  error spec.phases[1].dependson: unknown field 'dependson'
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
  nothing. `true`/`false` — and YAML's `yes`/`no`/`on`/`off` — are booleans;
  quote them where a string is meant.

The accepted fields are declared once, in `src/fluxion/config/schema.cr`; the
tables in this document describe the same set.

---

## `spec.target`

```yaml
spec:
  target:
    os:
      distribution: debian     # required
      codename: bookworm       # debian/ubuntu: preferred over release
      release: "12"            # optional; `version` is accepted as an alias
```

Supported distributions are `fedora`, `arch`, `opensuse`, `debian`, and
`ubuntu`. Common derivatives resolve to their base — CachyOS, EndeavourOS,
Manjaro, and Garuda are `arch`; Pop!\_OS and Linux Mint are `ubuntu` — because
that is the right answer for every decision Fluxion makes from the value.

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
    statePath: ~/.local/share/fluxion/state/developer-workstation.json
```

| Field | Description |
|---|---|
| `dryRun` | Config-level dry-run default. The CLI dry-run modes still force non-mutating execution regardless. |
| `continueOnError` | Default for steps that set neither `execution.continueOnError` nor `spec.continueOnError`. |
| `requireSudo` | Require a successful sudo preflight before any live mutation. TUI runs may authenticate through the shared sudo session; non-interactive runs need `sudo -n -v` to succeed. Dry runs never authenticate. |
| `statePath` | Compatibility field: accepted, must not be blank, and otherwise ignored. Runtime state uses Fluxion's profile state directory. |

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
| `when` | no | Host condition for the whole phase. |
| `restartPolicy` | no | What has to happen before later work is meaningful. |
| `execution.continueOnError` | no | Default `true`. |
| `steps` | yes | At least one step. |

Phases are topologically sorted by `dependsOn`, so declaration order is a
convenience rather than the contract. A phase with
`execution.continueOnError: false` hard-fails on its first failed step and
blocks the phases that depend on it. With the default `true`, failures are
reported but the phase completes and its dependents can still run.

A phase whose `when` is unmet contributes no steps, but each of its steps is
still reported as skipped with `phase <name> when.<reason>`. A step that
vanished from `plan` entirely would look like it was never in the profile.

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
75, the checkpoint code, so a wrapper running several profiles knows to stop.
Because the phase is recorded as completed, the next `--skip-already-installed`
run skips it and does not ask again.
`requires-new-shell` runs later effects through a fresh login shell wrapper, so
tools installed into shell startup paths are visible to what follows.

A phase that ran nothing never carries its restart policy: it has nothing for
the user to log out of. That covers a phase skipped whole, and also one that
was entered but whose every item was skipped (by a probe under `--re-probe`,
or from state when the phase holds an assert and so is never skipped whole) or
that only re-checked asserts. Such a phase is recorded as completed and the run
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
- name: base-packages           # required, unique across the WHOLE profile
  kind: dnf-packages            # required, from the kind table below
  description: "Everything a shell needs"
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
| `name` | yes | Unique across the whole profile, not merely within the phase. |
| `kind` | yes | One of the ids in the kind table. Surrounding space and case are normalized before lookup. |
| `description` | no | One line, shown in plans and reports. |
| `when` | no | Host condition for this step. |
| `execution.continueOnError` | no | Overrides the kind default and `spec.continueOnError`. |
| `spec` | all but Control | The kind-specific payload. |

Step names are unique profile-wide because they are the handle for
`state forget`, `explain --item`, and the TUI selector — a name that identified
two different things would make each of those ambiguous.

`spec.probeCommand` is accepted by every kind that has an observable footprint.
It answers "is this already here" without changing anything, which is what makes
`--skip-already-installed` and `status` meaningful.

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
| `hostname` | The short host name, compared case-insensitively. |
| `gpu` | The vendor of a display adapter present: `amd`, `intel`, `nvidia`, `other`, or `none` for a machine that has no display adapter. A machine with an Intel iGPU and an NVIDIA card matches both. |
| `chassis` | `laptop`, `desktop`, `server` or `other`, from the SMBIOS chassis type; a machine with a battery counts as a laptop when SMBIOS does not say. |
| `virtualization` | `none` (bare metal), `vm` or `container`. |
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
`chassis` from DMI and the power supplies, `virtualization` from DMI and the
marker files container runtimes leave.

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

`spec.sources` declares package repositories and Flatpak remotes that run as a
prelude, before any selected step needs that package manager. Sections for a
manager no selected step uses are reported as skipped rather than applied:
adding a Debian repository on a Fedora host is work the user asked for but the
machine cannot use.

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
          system: true
          checksum:
            algorithm: sha256
            value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

The sections are `apt`, `dnf`, `rpm` (an alias for `dnf`), `zypper`, and
`flatpak`, and each entry's `spec` is exactly the corresponding repository
kind's. An entry's `kind` is optional — the section already decides it — and
is an error when it names a different kind. Entries are validated whether or
not this host will use them.

There is no `pacman` section, and writing one is an "unknown field" error
rather than something silently ignored: declare a pacman repository as a
[`pacman-repository`](#pacman-repository) step in a phase.

The repository and remote kinds these sections use are also available as
ordinary phase steps. Use `sources` when the repository should exist before
anything that needs it, and a phase step when the prelude runs too early — for
example when the repository itself depends on a package installed earlier.

---

## Kinds

`fluxion kinds` prints this list from the same table `validate` accepts and the
executor runs, so the three cannot drift apart. It is reproduced here in the
same order.

| Kind | Category | What it does |
|---|---|---|
| `apt-packages` | Packages | Install packages with apt. |
| `aur-packages` | Packages | Install AUR packages with paru or yay. |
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
`cargo-packages`, `flatpak` and `tool-packages` always install one item per
process.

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

### `apt-packages`, `dnf-packages`, `pacman-packages`, `zypper-packages`

The system package managers. Each takes `packages`, an optional
`continueOnError`, and optional pre-install `actions`:

```yaml
- name: base
  kind: apt-packages
  spec:
    actions:
      - action: update
      - action: upgrade
    packages: [git, curl]
```

| Kind | Accepted actions |
|---|---|
| `apt-packages` | `update`, `upgrade`, `dist-upgrade` |
| `dnf-packages` | `check-update`, `upgrade`, `swap`, `groupupdate`, `group-update` |
| `pacman-packages` | `sync-upgrade`, `syu`, `upgrade` |
| `zypper-packages` | `refresh`, `update`, `dup`, `dup-from` |

An action may be a bare string or an object with `action` and `args`.

Actions run first, one process each. The packages that still need installing —
everything, or with `--skip-already-installed`/`--re-probe` only what the probes
report missing — then go into one `install` transaction. If that fails, each is
installed in its own process, so a bad name fails only its own item. Each
package is reported and recorded as its own item either way; the batch's output
and time are shown against the first package in it.

### `aur-packages`

```yaml
- name: aur-tools
  kind: aur-packages
  spec:
    packageManager: paru        # required: paru | yay
    packages: [visual-studio-code-bin]
```

This is the one package kind whose manager is a choice rather than a property of
the kind, because paru and yay are interchangeable. AUR helpers refuse to run as
root and escalate themselves for the pacman steps that need it, so Fluxion never
wraps them in `sudo`.

### `cargo-packages`

```yaml
- name: crates
  kind: cargo-packages
  spec:
    packages: [cargo-edit]
```

Each crate is probed in `cargo install --list`, asking the same `cargo` the
`tool-packages` probe below does: the one on `PATH`, else `$CARGO_HOME/bin/cargo`.

Prefer `tool-packages` with the `cargo-binstall` backend where a prebuilt binary
exists: it downloads instead of compiling.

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
argv interface — it is a set of shell functions — so its operands are
interpolated into a shell command and are rejected unless they are inert
(letters, digits, `.`, `_`, `+`, `-`).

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
    apps:                       # `appIds` is accepted as an alias
      - com.spotify.Client
      - org.telegram.desktop
```

Each id is installed with `flatpak install -y REMOTE ID`, so an id may name an
extension or runtime as well as an app, for example an OBS Studio plugin
(`com.obsproject.Studio.Plugin.DroidCam`). The probe lists every installed ref
(`flatpak list --columns=application`), so such an item reads as installed once
it is, and no `probeCommand` is needed.

Declare the remote itself with `flatpak-remote`, or under `spec.sources`, rather
than hiding it in a shell command where nothing verifies it.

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
Editing an inline body changes the phase fingerprint, so the step runs again
instead of being skipped as already done.

Item fields are `name`, `shell`, `args`, `cwd` or `workingDir`, `env`, `sudo`,
`allowedExitCodes`, `creates`, `unless`, `confirm`, `timeout`, `timeoutSeconds`,
and `when`. A bare string in `scripts` is a local path. An item whose `when`
is unmet on this host is left out and listed as skipped; the rest of the step
still runs.

An inline `content` body is handed to its interpreter untouched: Fluxion
substitutes nothing into it, so `${1:-default}` and `${array[@]}` are the
shell's. Pass profile values in through `env` or `args`.

Relative script, working-directory, and `creates` paths resolve from the
directory holding the profile, which is also the default working directory. The
interpreter comes from the shebang, falling back to `/bin/bash`, and the script
runs in a PTY so sudo prompts are handled by the TUI.

Items with `confirm` require `fluxion apply --yes`. Neither plain nor TUI
execution prompts for them; dry-run, plan, and probe-only need no approval.

A step that runs a single script may put the item's fields directly in `spec`
instead of using a one-element `scripts` list.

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

An object item takes the same option fields as a `shell-scripts` item —
`name`, `shell`, `cwd` or `workingDir`, `env`, `sudo`, `allowedExitCodes`,
`creates`, `unless`, `confirm`, `timeout`, `timeoutSeconds` and `when` — and
they belong on the item: the step's own `spec` takes only `shell`,
`workingDir`, `commands`, `continueOnError` and `probeCommand`, so a
`timeoutSeconds` beside `commands` is an unknown-field error rather than a
timeout that is quietly not applied.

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
        source: ./files/tool/local.conf
```

Each item needs an absolute `destination` and exactly one of a string `content`
or a local `source`. A relative `source` resolves against the directory
holding the profile, like every other local path. Optional fields are `name`,
`owner`, `group`, `mode` and `when`. `writes` is accepted as an alias for
`files`.

`mode` is three or four octal digits, quoted or not: `0644`, `"0644"` and `644`
are the same mode.

`content` is interpolated like any other string, so a `${...}` meant for
whatever reads the file later has to be escaped as `$${...}` — see
[`spec.vars`](#specvars).

There is no per-item `sudo`. Fluxion derives the privilege it needs from the
destination's parent directory: an unprivileged atomic rename when that
directory is writable, a structured `sudo install` when it is a secure
root-owned directory, and a refusal otherwise. So an item cannot ask for a
privileged write into a directory it can already write, nor opt out of `sudo`
for somewhere like `/etc`.

The list has to hold at least one usable item. An empty list, or one whose every
item was rejected, is reported as an error rather than dropped from the plan.

### `nerd-fonts`

Delegates to [`nerd-fonts-installer`](https://github.com/worxbend/nerd-fonts-installer).
Fluxion resolves the tool from `PATH`, then from its cache under
`~/.cache/fluxion/tools`, then downloads and checksum-verifies the release asset
for this platform.

```yaml
- name: nerd-fonts-install
  kind: nerd-fonts
  spec:
    config: ./nerd-fonts.yaml
    probeCommand: "fc-list | grep -qi JetBrains"
```

`config` — or `configPath`, an accepted alias — must be a path to a
nerd-fonts-installer config. Relative paths resolve against the profile's
directory. An inline object is rejected: the installer owns that schema, and
the file is in its format, not Fluxion's.

```yaml
release: v3.4.0
destination: ~/.local/share/fonts/NerdFonts
refresh_font_cache: true
families: [JetBrainsMono, Hack]
```

Fluxion hashes that file's bytes into the phase fingerprint, so editing it
re-runs the step; it never parses it to decide what runs. Pinning the font
release is the installer config's job now — Fluxion used to refuse a mutable
`latest` here, and that check moved with the work.

The step is one item, not one per family. Fluxion cannot see inside the config
and the installer applies it as a whole, so `probeCommand` is the way to make
the step skippable.

### `dotfiles-apply`

```yaml
- name: dotfiles-core
  kind: dotfiles-apply
  spec:
    config: ~/.dotfiles/install.conf.yaml
    installerVersion: v0.4.2
    probeCommand: "test -f ~/.zshrc && test -f ~/.gitconfig"
```

`config` or `configPath` must be a path string; an object is rejected, because
Dotbot owns that schema. The executor downloads `dotbot-go` from its pinned
release, extracts the configured binary entry, and runs it with `--config`.

`fluxion plan` runs `dotbot plan -c <config> --output json` and `fluxion dry-run`
runs `dotbot -c <config> --dry-run`, so the preview is Dotbot's own per-link plan
rather than an opaque command string. Force-linked entries replace matching
local paths when applied.

### `binstaller-profile`

Delegates binary tool distribution to
[`binstaller`](https://github.com/worxbend/binstaller). Fluxion does not
re-declare your tool list: it points at the `BinaryDistributionProfile` you
already maintain and maps its own verbs onto binstaller's.

| Fluxion | binstaller |
| --- | --- |
| `plan`, `dry-run` | `plan` |
| `apply` | `apply` |
| `status`, `diff` | `versions` |

`dry-run` never invokes `apply`, so a preview cannot touch the machine.

```yaml
- name: developer-binaries
  kind: binstaller-profile
  spec:
    config: ~/.config/binstaller/config.yaml
    only: [yazi, neovim]        # optional; empty means every tool in the profile
    skip: [zig]                 # optional
    locked: true                # optional; requires lockFile
    lockFile: ~/binstaller.lock.json
    installerVersion: v0.5.0    # assertion, not a choice — see below
    continueOnError: false
```

Resolution order is an installation already on `PATH`, then Fluxion's cache
under `~/.cache/fluxion/tools`, then a download verified against a SHA-256 held
in Fluxion's own pinned catalog — not a sidecar served alongside the release,
which would prove nothing. Fluxion never shadows a `binstaller` you manage
yourself.

`config` must be a path; an inline profile object is rejected, because
binstaller owns that schema. `locked: true` requires `lockFile`, since a lock
without a lock file pins nothing — but `lockFile` alone is honoured and passed
through.

`installerVersion` is an assertion rather than a knob: Fluxion holds a digest
for exactly one release, so naming another is a validation error that says
which one it has. Omit it to take the pinned release.

Fluxion hashes the referenced config's bytes — and `only`, `skip`, `locked` and
`lockFile` — into the phase fingerprint, so changing any of them re-runs the
step. It never parses the file to decide what runs. `fluxion lint` reads it
best-effort and warns when it does not set `spec.policy.mode: strict` or when
an entry declares no checksum; `fluxion doctor` checks it exists.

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
`docker ps` keeps saying permission denied until the user logs out. Fluxion
detects that by comparing `id -nG` (this process's own credentials, fixed at
login) against `id -nG <user>` (re-read from the group database) and raises a
restart checkpoint when they disagree. Set `logoutCheckpoint: false` for
containers and image builds, where there is no session to log out of.

Membership is append-only. There is no removal syntax, and `-docker` or
`!docker` are rejected rather than ignored: silently dropping a user out of a
group they depend on is a worse failure than having to run `gpasswd -d` by hand.

`createMissing` is off by default. The groups people want here (`docker`,
`libvirt`, `kvm`) are created by their own package, so a missing one usually
means a typo or a package that was not installed — and quietly creating a real
but useless group hides that.

When Fluxion itself runs under `sudo`, `SUDO_USER` is used rather than `root`.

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
`git config --get`, so a key already holding the desired value is left alone and
`fluxion diff` can report drift per key. `system` scope writes `/etc/gitconfig`
and uses sudo.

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

Fluxion initializes a staged repository, fetches the configured commit directly,
checks out `FETCH_HEAD` detached, verifies the exact origin and HEAD, then moves
the checkout into place without overwriting an existing path. The pin stays
fetchable even after the upstream default branch advances past a shallow
`depth`. An existing destination is inspection-only: a mismatched origin or HEAD
fails without pulling, resetting, or overwriting. The legacy `update` field is
accepted only as `none`. Recursive submodule checkout allows HTTPS only.

### `systemd-unit`

```yaml
- name: services
  kind: systemd-unit
  spec:
    scope: system            # system (default) | user
    units:
      - { name: docker, enabled: true, state: started }
      - { name: sshd, enabled: false, state: stopped, mask: true }
```

A bare name is treated as a `.service`, and a bare string is a unit to enable and
leave in its current state. `state` is `started`, `stopped`, or `unchanged`.
`scope: user` acts on your own manager and uses no sudo.

A unit cannot be both masked and enabled: masking is a refusal to start, so the
pair is a contradiction rather than a precedence question.

`systemctl is-enabled` is read by its output word rather than its exit code,
because several non-zero codes mean different things. `static`, `indirect`,
`generated`, and `alias` units are never passed to `enable` — that is an error
for a unit with no `[Install]` section, and it is already reachable as a
dependency. When `systemctl` is absent (containers, image builds) the step is
skipped rather than failed, so the same profile stays usable in CI.

### `system-setting`

```yaml
- name: clock-and-locale
  kind: system-setting
  spec:
    localRtc: false
    ntp: true
    timezone: Europe/Warsaw
    hostname: workstation
    locale:
      LANG: en_US.UTF-8
```

At least one setting must be present; a step that declares none is a
configuration mistake, not a no-op. Every setting has a built-in probe that
reads the current value back — `timedatectl show -p NTP|LocalRTC|Timezone`,
`hostnamectl --static`, and `localectl status` for each locale variable — so
under `--skip-already-installed` or `--re-probe` only what actually differs is
applied, and `status` shows each setting as installed or missing rather than
unknown. No `probeCommand` is needed; a typed probe takes precedence over one.
Where the tools cannot answer (a container without systemd), the setting is
reported unknown and applied.

### `system-update`

```yaml
- name: full-update
  kind: system-update
  spec:
    packageManager: zypper   # dnf | zypper | pacman | apt
    distUpgrade: true        # zypper dup / apt full-upgrade
    refreshOnly: false       # metadata only
    timeout: PT2H            # ISO-8601 or 30m; default 2 hours
```

`packageManager` is required and must own the whole system's packages — Cargo
and Flatpak each own a slice of it, so "upgrade everything" has no meaning for
them. `distUpgrade` and `refreshOnly` are mutually exclusive: one asks for the
largest possible upgrade and the other for none at all. `distUpgrade` is
required on rolling releases such as openSUSE Tumbleweed, where a plain `update`
is the wrong verb.

`dnf check-update` exits **100** when updates are available. That is a successful
outcome and is treated as one — otherwise a refresh step would fail on exactly
the machines that had something to install.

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
other nineteen. The backend must be on `PATH`; the step fails with an actionable
message rather than a confusing command-not-found. Package names must be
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
are unknown to `status` and rerun under `--re-probe` unless the step has a
`probeCommand`, which then answers for every package in the step.

### `toolchain`

```yaml
- name: rustup
  kind: toolchain
  spec:
    kind: RUSTUP             # RUSTUP | JULIAUP | SDKMAN | GENERIC
    installScriptUrl: https://sh.rustup.rs
    sha256: 6c30b75a75b28a96fd913a037c8581b580080b6ee9b8169a3c0feb1af7fe8caf
    installArgs:
      - "-y"
      - "--no-modify-path"
    postInstallEnvSource: ~/.cargo/env
    continueOnError: true
    probeCommand: "test -f ~/.cargo/bin/rustup"
```

The `kind` inside `spec` names the toolchain family and is unrelated to the
step's own `kind: toolchain`. `installScript` is accepted as an alias for
`installScriptUrl`.

`sha256` is required. Installer endpoint updates are fail-closed on purpose:
review the new script, update the digest, and rerun rather than executing changed
upstream bytes implicitly.

### `oh-my-zsh`

```yaml
- name: oh-my-zsh
  kind: oh-my-zsh
  spec:
    revision: c5ba74cf02cce4c342153f79089100194f30940f
    sha256: 95118b50d062198597e2b73d3a57b609fd95ca68cdc86faf4460d955f0172b61
    installDir: ~/.oh-my-zsh    # optional, default: ~/.oh-my-zsh
    probeCommand: "test -d ~/.oh-my-zsh"
```

`revision` must be a full 40-character commit, not `master`, a branch, or a
mutable tag — anything that can move would make the digest meaningless.
`sha256` verifies that revision's `tools/install.sh` before it runs.

### `default-shell`

```yaml
- name: zsh-default
  kind: default-shell
  spec:
    shell: /bin/zsh             # `shellPath` is accepted as an alias
    probeCommand: "getent passwd $USER | cut -d: -f7 | grep -q zsh"
```

The shell must be an absolute path to an executable. Live execution runs
`sudo chsh -s <shell> <target-user>` through the same authenticated runner as
every other privileged effect.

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
probes the item rewrites it with the declared source and keyring. A plain
`--skip-already-installed` run still trusts a completion recorded in state;
`--re-probe` does not.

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
    config: /etc/pacman.conf                 # default and only accepted value
    sigLevel: Required TrustedOnly
    include: /etc/pacman.d/chaotic-mirrorlist
    enabled: true                            # default: true
```

Execution probes the repository header with structured `grep` arguments. When
the repository is missing, Fluxion reads only a bounded, root-owned,
non-symbolic config beneath secure privileged directories, stages the complete
replacement privately, and installs it with a structured `sudo install` command
before `sudo pacman -Sy`. Optional includes are normalized direct children of
`/etc/pacman.d`. The repository name is the item key.

`sigLevel` accepts only Pacman's documented trust-policy tokens. It is a fold
rather than a set — later tokens override earlier ones, and `Package`/`Database`
prefixes scope an override to one side — so an enabled repository must end up
requiring signed, trusted packages *and* databases. `Required TrustedOnly`
satisfies both. Validation fails when the server is not HTTPS or contains
user-info, or when an enabled repository omits or weakens `sigLevel`. The step
is not checked against `spec.target`; guard it with `when: {distribution: arch}`
in a profile that also serves other distributions.

#### `flatpak-remote`

```yaml
- name: flathub
  kind: flatpak-remote
  spec:
    remote: flathub               # required
    url: https://flathub.org/repo/flathub.flatpakrepo  # required
    system: true                  # default: true; false adds the user remote
    checksum:
      algorithm: sha256
      value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
```

The descriptor is verified and only its local path is passed to
`flatpak remote-add --if-not-exists`; the URL never reaches Flatpak. With
`system: false`, Fluxion adds `--user`. The checksum is not optional here,
unlike the other repository kinds, because the descriptor is what tells Flatpak
which keys to trust. The remote name is the item key.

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
    resumeFrom: next             # next (default) | current
    exitCode: 75                 # default: 75, between 0 and 255
```

Writes a resumable checkpoint and stops cleanly. `resumeFrom: next` records the
interrupt step as complete; `current` resumes at it.

Fluxion records the profile's identity and a fingerprint of its configuration in
state, so a later apply refuses to resume against state written for something
else. Use `fluxion state reset --force` when discarding it is what you mean.

### `shell-reload`

```yaml
- name: reload-zsh
  kind: shell-reload
  description: "Pick up the toolchains installed above"
  spec:
    shell: zsh                   # zsh | bash | sh
```

Use this when an earlier step writes shell startup files that later commands
need to observe.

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

An assert runs on every apply, including `--skip-already-installed` ones. Its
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

Every diagnostic names the config path that caused it, and all of them are
reported at once, so a profile with five mistakes takes one run to fix.

- A field Fluxion does not know is an error, at every level, as is a value of
  the wrong type or a key declared twice. See [Strictness](#strictness).
- A `when` block must be fully understood: no unknown matcher, no matcher
  without a value, no word outside a closed vocabulary.
- Steps, phases and source entries this host skips are validated like the rest.
- `apiVersion` and `kind` must be present and exact.
- `metadata.name` must not be blank or contain spaces.
- `spec.target.os.distribution` is required and must be a supported value.
- `spec.phases` needs at least one phase, and each phase at least one step.
- Phase names are unique across the profile.
- `dependsOn` must name declared phases and must not form a cycle.
- Step names are unique across the whole profile.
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

## Dry-run and safety guarantees

`fluxion dry-run` and `fluxion apply --dry-run` render selected, skipped, and
source-setup work without mutating anything:

- Dry-run does not install packages, write files, download binaries, add remotes
  or repositories, save interrupt state, or run shell commands.
- Package, Flatpak, Cargo, and SDKMAN items are attempted independently within a
  step.
- Source setup runs before the package steps that need it and fails before them
  unless policy allows continuation.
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
apiVersion: initkit.io/v1alpha1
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
