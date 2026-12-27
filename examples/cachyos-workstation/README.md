# A CachyOS workstation, start to finish

One profile that does what `just arch-full-install` does in
[system-bootstrap](https://github.com/w0rxbend/system-bootstrap): upgrade the
system, install the packages, the shell, the toolchains, the binaries, the
fonts and the Flatpak applications, link the dotfiles, and set up tmux.

It is also the example to start from for a workstation of your own: every
part is a short file, and the parts that depend on the machine say so.

## Running it on a fresh install

```bash
# 1. Fluxion (installs to ~/.local/bin, touches nothing else)
curl --proto '=https' --tlsv1.2 -sSfL https://worxbend.github.io/fluxion.cr/install.sh | sh

# 2. The dotfiles, the binstaller profile and the font list this profile reads
sudo pacman -S --needed git
git clone https://github.com/w0rxbend/system-bootstrap.git ~/.system-bootstrap

# 3. This directory, from a checkout of Fluxion or copied anywhere you like
cd fluxion.cr

~/.local/bin/fluxion validate -c examples/cachyos-workstation/   # is it well-formed, here?
~/.local/bin/fluxion plan     -c examples/cachyos-workstation/   # what is selected on this machine
~/.local/bin/fluxion dry-run  -c examples/cachyos-workstation/   # what each step would do; changes nothing
~/.local/bin/fluxion apply    -c examples/cachyos-workstation/
```

`dry-run` is worth reading once. It asks binstaller, dotbot and the font
installer for their own plans, so it lists every binary, every link — and
every existing file a link would replace.

Run `apply` from a terminal in the desktop session: the dotfiles' Arch
overlay sets GNOME keybindings with `gsettings`, which needs the session bus.

### What asks for the password, and when

Once, before anything changes. Fluxion works out which steps need root, says
so, and lets `sudo` ask on the terminal; it never sees the password. The
session is kept alive for as long as the run lasts, so nothing asks again an
hour in — not pacman, not `flatpak install --system`, not
`chsh` or `usermod`, and not binstaller, which makes five links for Neovim
under `/usr/bin` and `/usr/local/bin` with a `sudo` of its own.

A second `apply` on a machine that already matches asks only for what
`system-update` needs: that step runs every time.

### What needs a logout

The last phase, `session`, makes zsh the login shell and adds you to the
`docker` and `libvirt` groups. Neither reaches the session you are in, so the
first `apply` ends by saying so and exits with code 75. Log out and back in;
nothing is left to run. Running `apply` again is harmless and exits 0.

Everything before that works without a new shell — `cargo-binstall` finds the
cargo that rustup installed a moment earlier.

## What is where

| `just` recipe | Script | Here |
|---|---|---|
| `arch-install` | `arch/00-system-update.sh` | `workstation.yaml` (phase `system`), `parts/shell.yaml`, `parts/session.yaml` |
| | `arch/02-base-packages.sh` | `parts/packages.yaml`, `parts/session.yaml` |
| `configure-system` | `configurations.sh` | `workstation.yaml` (`clock`, `git-identity`) |
| `install-cli-tools` | `cli-tools.sh` | `parts/toolchains.yaml` |
| `install-binaries` | `binary-dist.sh` | `parts/binaries-and-fonts.yaml` |
| `install-zsh-plugins` | `oh-my-zsh-plugins.sh` | `parts/shell.yaml` |
| `install-fonts` | `nerd-fonts.p0.sh` | `parts/binaries-and-fonts.yaml` |
| `install-flatpaks` | `flatpak.sh` | `parts/flatpak.yaml` |
| `install-dev-tools` | `install_golang.sh`, `cargo-packages.sh`, `sdkman-packages.sh` | `parts/toolchains.yaml` |
| `apply-dotfiles` | `apply-dotfiles.sh` | `parts/dotfiles.yaml` |
| `install-tmux-plugins` | `oh-tmux-plugin-manager.sh` | `parts/dotfiles.yaml` (phase `tmux`) |
| `install-obs` (not part of `arch-full-install`) | `flatpak-obs-plugins.sh` | `parts/flatpak.yaml`, step `obs-studio`, switched off |

`workstation.yaml` is the profile. Its `spec.include` lists the parts in the
order they are merged, then `parts/container.yaml`, then the file for this
host if there is one. `fluxion render -c examples/cachyos-workstation/` prints
the single document all of that comes to on the machine you run it on.

The checkout is named once, as `spec.vars.bootstrap` in `workstation.yaml`.

### Where it differs from the scripts

- **Pinned, not "latest".** Every installer script is fetched at a digest and
  refused if it changed; the three Oh My Zsh plugins and TPM are commits.
  Oh My Zsh itself is the exception: its installer is pinned, and what that
  installs is upstream's current branch, so that `omz update` keeps working.
  `fluxion pin -c examples/cachyos-workstation/` says what moved upstream;
  `--write` re-pins the installers after you have read them, and
  `--upgrade --write` moves the commits to their upstream heads.
- **Packages where Arch has them.** `go`, `pyenv`, `python-poetry`, `uv`,
  `pnpm`, `starship`, `helm` and `kustomize` come from pacman instead of
  eight `curl | sh` installers, and are upgraded with the system. rustup,
  cargo-binstall, SDKMAN, nvm, juliaup, Miniforge and dotenvx stay with their
  own installers: `~/.zshrc` looks for them in your home directory.
- **Three packages are gone from the repositories** and are not installed:
  `clang-tools-extra` (now part of `clang`), `mesa-libgl` (now part of
  `mesa`), `mesa-vdpau` (dropped by Mesa). Two were renamed:
  `ttf-font-awesome` is `woff2-font-awesome`, `texlive-core` is
  `texlive-basic`. `com.oguzhaninan.Stacer` has left Flathub; the pacman
  `stacer` is installed, on CachyOS only, which is the one that packages it.
- **Nothing is repeated.** A second run installs nothing it finds in place.
  On a machine the scripts already set up, the first run mostly looks: it
  installs what is missing, and marks as explicitly installed
  (`pacman -D --asexplicit`) any listed package that is there only as another
  package's dependency, so that removing that other package later does not
  take it away.
- **In the order of the files.** Phases run in the order `workstation.yaml`
  lists its parts, each after what it depends on: system, packages, shell,
  toolchains and their tools, binaries, fonts, applications, dotfiles, tmux,
  and the login session last.

## A file for one machine

`hosts/<hostname>.yaml` is read on the machine of that name and nowhere else.
It is a `ProfileOverlay`: it names the phases and steps it changes and says
only what differs. It is merged last, so it can change anything.

```yaml
# hosts/tower.yaml
apiVersion: fluxion.dev/v1alpha1
kind: ProfileOverlay
metadata:
  name: host-tower
spec:
  vars:
    bootstrap: ${HOME}/Projects/system-bootstrap    # the checkout lives elsewhere here
  phases:
    - name: apps
      steps:
        - {name: obs-studio, enabled: true}         # wanted on this machine
        - {name: video-and-graphics, enabled: false}
    - name: packages
      steps:
        - name: tower-only
          pacman-packages: [openrgb]
```

`hosts/e2e.yaml` is a real one: it belongs to the container the test suite
applies this profile in. For hardware rather than a hostname, guard a step —
`when: {gpu: amd}` in `parts/packages.yaml` — or a whole overlay, as
`parts/container.yaml` does with `when: {virtualization: container}`.
`fluxion facts` prints what this machine answers to each of those.

## How it is tested

`e2e/scenarios/cachyos-workstation-dry-run` validates and dry-runs the whole
profile in a CachyOS container on every run of the suite, and proves the dry
run changed nothing.

`e2e/scenarios/cachyos-workstation-apply` applies it for real in a container
booted with systemd, checks the result — packages, services, groups, login
shell, dotfile links, fonts, and that an interactive zsh reading the linked
`~/.zshrc` finds every tool — then applies again and requires that nothing ran
and nothing changed, and that `status` and `diff` report no drift. It
downloads well over ten gigabytes, so it runs only when named:

```bash
./dev e2e cachyos-workstation-apply
```

A container is not a workstation, and the profile says where it differs
instead of the test looking away:

| Not exercised in the container | Because | Where it is left out |
|---|---|---|
| `timedatectl set-ntp true` | systemd-timesyncd does not run in a container | `parts/container.yaml` |
| starting `docker.service` and `libvirtd.service` (both are enabled) | dockerd needs the host's netfilter | `parts/container.yaml` |
| eight of the eleven Flatpak groups | about 20 GB of disk; nothing about them is different | `hosts/e2e.yaml` |
| the real `gsettings` | no session bus; a stub records the calls | the scenario's `setup.sh` |
| building the `v4l2loopback` module | no kernel headers in a container; the package installs | — |
| the Intel GPU package | the container sees the host's GPU | — |
| 39 of the 42 font families, and the dotfiles' contents | the scenario's copy of the checkout is cut down | `e2e/fixtures/system-bootstrap` |
