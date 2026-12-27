<p align="center">
  <a href="https://worxbend.github.io/fluxion.cr/">
    <img src="docs/assets/banner.svg" alt="Fluxion — turn a fresh Linux machine into your machine" width="100%">
  </a>
</p>

<p align="center">
  <a href="https://github.com/worxbend/fluxion.cr/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/worxbend/fluxion.cr/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://github.com/worxbend/fluxion.cr/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/worxbend/fluxion.cr?color=1fa35c&label=release"></a>
  <a href="LICENSE"><img alt="MIT licence" src="https://img.shields.io/github/license/worxbend/fluxion.cr?color=1fa35c"></a>
  <img alt="Crystal 1.21" src="https://img.shields.io/badge/Crystal-1.21-14201a?logo=crystal&logoColor=white">
  <img alt="Arch Linux" src="https://img.shields.io/badge/Arch_Linux-tested-1793d1?logo=archlinux&logoColor=white">
  <img alt="CachyOS" src="https://img.shields.io/badge/CachyOS-tested-00ccaa">
  <a href="https://github.com/worxbend/fluxion.cr/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/worxbend/fluxion.cr?style=flat&color=ffd84a&labelColor=14201a"></a>
</p>

<p align="center">
  <a href="https://worxbend.github.io/fluxion.cr/"><b>🌐 Website</b></a> ·
  <a href="#-install"><b>📦 Install</b></a> ·
  <a href="#-quick-start"><b>🚀 Quick start</b></a> ·
  <a href="docs/config-schema.md"><b>📖 Profile reference</b></a> ·
  <a href="examples/cachyos-workstation"><b>🧩 Full example</b></a> ·
  <a href="CHANGELOG.md"><b>📝 Changelog</b></a>
</p>

---

**Fluxion sets up a Linux workstation from a YAML file, the way `kubectl apply` sets up a cluster.**
You describe the machine you want — packages, toolchains, dotfiles, fonts, services, shell.
Fluxion shows you the exact commands it would run, then runs them, and skips whatever is already in place.

```bash
fluxion validate -c workstation.yaml   # is this profile sound?
fluxion dry-run  -c workstation.yaml   # what would it do?
fluxion apply    -c workstation.yaml   # do it
```

It is built for **Arch Linux and CachyOS**, and that is where it is tested by applying real profiles to real systems.
Fedora, Debian/Ubuntu and openSUSE have step kinds too, covered by unit tests only — [docs/quality.md](docs/quality.md) says exactly what is proven where.

## ✨ Why Fluxion

Fresh machines are exciting for about five minutes. Then you remember you need Git, Zsh, Docker, Flatpak apps, `kubectl`, Rust, fonts, dotfiles, and that one command you always forget.
Fluxion makes that repeatable without turning your dotfiles repo into a pile of shell scripts nobody dares change.

<table>
<tr>
<td width="50%" valign="top">

### 📜 Declarative
One profile describes the whole machine, in a manifest format you already know: `apiVersion`, `kind`, `metadata`, `spec`. 35 step kinds, from `pacman-packages` to `systemd-unit`.

</td>
<td width="50%" valign="top">

### 🔁 Convergent
`apply` asks the machine first and skips what is already there. Run it twice and the second run does nothing. Remove a package by hand and the next run puts it back.

</td>
</tr>
<tr>
<td valign="top">

### 👀 Preview you can trust
`dry-run` and `apply` are the same code with mutation switched on or off, so the commands you review are the commands that run.

</td>
<td valign="top">

### 🔐 Pinned and verified
Every download is HTTPS-only, size-bounded and digest-checked before use. Sudo asks for your password once, up front, and Fluxion never sees it.

</td>
</tr>
<tr>
<td valign="top">

### 🧩 Composable
Split a profile across files, add per-host overlays, and guard steps with `when` rules — `chassis: laptop`, `gpu: nvidia`, `hostname: tower`.

</td>
<td valign="top">

### 🖥️ CLI and TUI
A full-screen terminal UI with Vim keys and 18 colour palettes on a terminal; plain lines, JSON or NDJSON in CI and pipes.

</td>
</tr>
</table>

## 👀 See it run

A dry run prints every command and changes nothing:

<p align="center"><img src="docs/assets/dry-run.svg" alt="fluxion dry-run output: two packages already installed are skipped, three would be installed with one pacman command, git config and the login shell would be set" width="820"></p>

<details>
<summary><b>▶️ Then <code>apply</code> does exactly that</b></summary>
<br>
<p align="center"><img src="docs/assets/apply.svg" alt="fluxion apply output: six items changed, three unchanged, none failed" width="820"></p>
</details>

<details>
<summary><b>🔁 And applying again finds nothing left to do</b></summary>
<br>
<p align="center"><img src="docs/assets/apply-again.svg" alt="fluxion apply output on the second run: zero changed, nine unchanged" width="820"></p>
</details>

<sub>These are real runs of the profile below in a CachyOS container, redrawn as images.</sub>

## 📦 Install

```bash
curl --proto '=https' --tlsv1.2 -sSfL https://worxbend.github.io/fluxion.cr/install.sh | sh
```

The script resolves the latest release, verifies its published SHA-256 before writing anything, and installs to `~/.local/bin/fluxion`.
It does not touch your shell startup files. Release binaries are static, for `amd64` and `arm64`.

<details>
<summary><b>🔍 Read the script first</b></summary>

Piping a script to a shell means trusting whatever served it. To read it before running it:

```bash
curl --proto '=https' --tlsv1.2 -sSfL https://worxbend.github.io/fluxion.cr/install.sh -o install.sh
less install.sh && sh install.sh
```

</details>

<details>
<summary><b>🛠️ Build from source</b></summary>

Requires Crystal 1.21 or newer.

```bash
git clone https://github.com/worxbend/fluxion.cr
cd fluxion.cr
shards install
shards build --release
./bin/fluxion --help
```

</details>

## 🚀 Quick start

Save this as `my-laptop.yaml`:

```yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: my-laptop
spec:
  phases:
    - name: base
      steps:
        - name: core-tools
          pacman-packages: [git, jq, zsh, ripgrep, fd]
        - name: debloat
          pacman-packages: {state: absent, packages: [nano]}

    - name: shell
      dependsOn: [base]
      steps:
        - name: git-identity
          git-config:
            entries:
              user.name: your-name
              pull.rebase: "true"
        - name: login-shell
          default-shell:
            shell: /usr/bin/zsh
```

Then preview it and apply it:

```bash
fluxion dry-run -c my-laptop.yaml
fluxion apply   -c my-laptop.yaml
```

```mermaid
flowchart LR
    A["📝 profile.yaml"] --> B["✅ validate"]
    B --> C["👀 dry-run"]
    C --> D["⚡ apply"]
    D --> E{"🔍 probe each item"}
    E -- already there --> F["⏭️ skip"]
    E -- missing or drifted --> G["🔧 run"]
    G --> H["💾 record state"]
```

Not sure where to begin? `fluxion generate` writes a starter profile for the machine you are on, and `fluxion import` turns what is already installed into one.

## 🧱 Writing profiles

A step is a kind and what it applies to. For a quick profile, skip the phases and list steps directly:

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
```

Things worth knowing:

- 📦 **Package lists install in one transaction**, and fall back to one package per process when that fails, so one bad name never loses the rest of the list.
- 🧭 **Phases run in the order they are written**, each after the phases it depends on. A phase whose dependency failed on a required step is reported as blocked, not silently skipped.
- 🎯 **`when` rules pick steps per host**, so one profile works on a laptop and a desktop, or on Arch and on Fedora.
- 🗂️ **A directory is a profile.** `fluxion apply -c ~/dotfiles/fluxion/` reads every YAML file in it as one profile: a base plus `ProfileOverlay` documents. [`examples/composed/`](examples/composed) is a small working example.
- 🧪 **`fluxion render`** prints what a composition comes to, and **`fluxion schema`** gives your editor completion for all of it.
- 🚫 **Typos are errors.** An unknown key fails validation with a did-you-mean suggestion and a line number.

> [!TIP]
> [`examples/cachyos-workstation/`](examples/cachyos-workstation) is a complete real workstation written this way — a hundred packages, seven toolchain installers, Flatpak applications, dotfiles, fonts — with a README on running it on a fresh install. It is the one to start from.

<details>
<summary><b>🗃️ All 35 step kinds</b></summary>
<br>

| Area | Kinds |
|---|---|
| 📦 System packages | `pacman-packages` · `aur-packages` · `aur-helper` · `apt-packages` · `dnf-packages` · `zypper-packages` · `flatpak-packages` · `system-update` |
| 🧰 Language tools | `toolchain` · `tool-packages` · `cargo-packages` · `sdkman-packages` · `binstaller-profile` |
| 🗄️ Package sources | `pacman-repository` · `apt-repository` · `rpm-repository` · `zypper-repository` · `flatpak-remote` · `gpg-key` |
| 🐚 Shell | `oh-my-zsh` · `default-shell` · `shell-scripts` · `commands` · `shell-reload` |
| 🏠 Files and dotfiles | `file-writes` · `dotfiles-apply` · `git-config` · `git-repo` · `nerd-fonts` |
| ⚙️ System | `systemd-unit` · `system-setting` · `user-groups` |
| 🚦 Control | `assert` · `manual` · `interrupt` |

`fluxion kinds` lists them, and `fluxion explain KIND` shows the fields and an example for one.

</details>

## ⌨️ Commands

| | Command | What it does |
|---|---|---|
| ⚡ | `apply` | Make the host match a profile; safe to repeat |
| 👀 | `dry-run` | The same traversal with mutation switched off |
| ✅ | `validate` | Would this profile run at all? |
| 📊 | `status` | What is installed, missing, unknown, or drifted |
| 🔀 | `diff` | Only what differs from this host |
| 🩺 | `doctor` | Is this host ready for this profile? |
| 💡 | `explain` | A kind's fields and an example, or why one item would run or skip |

<details>
<summary><b>📚 The other 19 commands</b></summary>
<br>

| Command | What it does |
|---|---|
| `plan` | The execution plan, as text, table, tree, or JSON |
| `lint` | Profile quality and safety advice |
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

</details>

Full reference: [docs/commands.md](docs/commands.md).

### 🖥️ The terminal UI

On a real terminal, `apply` and `dry-run` open a full-screen interface instead of printing lines.

- 🌳 A fold tree of phases and steps to select from, with a pane showing what each row would do.
- 📈 A live view of the run: progress bar, a spinner on whatever is in flight, and the output of every step.
- ↩️ If a previous run finished part of the profile, the selector offers to skip that part.
- ⌨️ Vim motions, folds, a `space` leader and a which-key menu. Press `?` for the full list.

`FLUXION_THEME` picks one of eighteen colour palettes, `FLUXION_ASCII=1` drops to plain characters, and `--no-tui` skips the interface — which happens automatically in CI or a pipe.
See [the terminal UI](docs/commands.md#the-terminal-ui) for the keys and the palettes.

### 🤝 Shared profiles

Profiles you want on more than one machine can live in a git repository and be installed by id:

```bash
fluxion registry add https://github.com/you/fluxion-profiles
fluxion remote-ls
fluxion registry install workstation
```

Installing writes a file and stops — running it stays a separate, deliberate step. See [docs/registry.md](docs/registry.md).

## 🛡️ What it will not do

These are deliberate, and each has a reason.

| | Rule | Why |
|---|---|---|
| 🔒 | **It will not run unverified bytes it fetched itself.** | Every download is HTTPS-only with no URL credentials, re-validated after each redirect, size-bounded while streaming, and digest-checked before use. A release asset that is not in Fluxion's pinned digest catalog is not installed. |
| 🪪 | **It will not pretend to verify what it delegates.** | Installing binaries is binstaller's job and fonts are nerd-fonts-installer's. Fluxion verifies the tool, then runs it; checksums for what *it* installs live in that tool's own profile. `fluxion lint` flags a binstaller profile without `spec.policy.mode: strict`. |
| 🧭 | **It will not trust `PATH` for anything privileged.** | A `sudo` step becomes `sudo -n -- <resolved target>`, where the target is a real path under a root-owned system directory with no writable ancestor. |
| 🔑 | **It asks for your sudo password once, or not at all.** | Before anything changes it works out whether the selected steps need root. If so, sudo asks once and the session is kept alive for the run. With nobody to ask it stops with exit 77, having changed nothing. See [docs/privileges.md](docs/privileges.md). |
| 👤 | **It will not apply as root** unless told to. | There is no safe way to drop back to your account for the steps that must not be root-owned. `--allow-root` is for a root login that means root. |
| ⏳ | **It will not prompt mid-run.** | Items marked `confirm` need `--yes` up front; a run that waits for input hangs unattended. A command of yours that stops to ask the terminal anyway is ended and reported within seconds. |
| ❓ | **It will not guess.** | An unanswerable probe reports *unknown*, not *missing*. Absence of evidence is not evidence of absence, and reinstalling on that basis would be wrong. |

## 🧪 How it is tested

Unit specs check the commands Fluxion builds. The end-to-end suite checks what those commands do: every scenario applies a real profile in a fresh **CachyOS** or **Arch** container, then

1. ✅ validates the profile,
2. 👀 dry-runs it and proves nothing changed,
3. ⚡ applies it and asserts the result,
4. 🔁 applies it again and proves nothing ran,
5. 📊 checks `status` and `diff` report no drift.

More than 120 scenarios run on both distributions in CI on every push, and a full workstation profile is applied start to finish before a release.
[docs/quality.md](docs/quality.md) is the honest map: what is proven on a real system, what only by unit specs, and what not at all.

## 📖 Documentation

| | |
|---|---|
| 📘 [Command reference](docs/commands.md) | Every command, flag and exit code |
| 📗 [Config schema](docs/config-schema.md) | Every kind and field of a profile |
| 🔑 [Privileges](docs/privileges.md) | How sudo is used, and when it asks |
| 🤝 [Registries](docs/registry.md) | Sharing profiles through git |
| 🏗️ [Architecture](docs/architecture.md) | How the pieces fit together |
| 🧪 [What is tested, and how](docs/quality.md) | What is proven, and what is not |
| 🛠️ [Development](docs/development.md) | Building, testing, releasing |
| 📝 [Changelog](CHANGELOG.md) | What changed, breaking changes first |

Example profiles live in [`examples/`](examples). The single-file `workstation-*.yaml` profiles show the same kinds for Fedora, Ubuntu and openSUSE.

<details>
<summary><b>☕ Coming from the Java implementation?</b></summary>
<br>

Fluxion began as a Java 25 / Mill / GraalVM project. This is a ground-up Crystal reimplementation of the same product: the same command surface, the same trust rules, and the same idea of what a profile describes.

State files written by the Java version are read directly, and `apply` asks the machine before it installs anything, so upgrading does not mean reinstalling what you already have. Profiles are written differently — the [migration page](https://github.com/worxbend/fluxion.cr/wiki/Migrating-from-Java) maps the old fields onto the current ones.

</details>

## 💚 Contributing

Small, boring improvements are welcome: clearer docs, more distro examples, better validation messages, more installer kinds, sharper TUI details, safer execution edges.

```bash
./dev check     # formatting, lints, specs and a static build, in Docker
./dev e2e       # every scenario: real profiles applied in CachyOS containers
```

Both must be clean. Neither needs a Crystal toolchain on your machine, and nothing is ever applied to it. See [docs/development.md](docs/development.md).

## 📄 Licence

[MIT](LICENSE).

<p align="center">
  <img src="docs/assets/logo.svg" alt="" width="40"><br>
  <sub>Read the dry run. Then let it go.</sub>
</p>
