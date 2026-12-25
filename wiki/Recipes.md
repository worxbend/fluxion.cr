# Recipes

Patterns worth copying, and why they are shaped the way they are.

## One profile, several distributions

Let host facts choose, with a `when` rule on each step:

```yaml
apiVersion: initkit.io/v1alpha1
kind: WorkstationProfile
metadata:
  name: workstation
spec:
  target:
    os:
      distribution: fedora
  phases:
    - name: core
      steps:
        - name: core-fedora
          kind: dnf-packages
          when:
            distribution: fedora
          spec:
            packages: [git, curl, ripgrep]

        - name: core-arch
          kind: pacman-packages
          when:
            distribution: arch
          spec:
            packages: [git, curl, ripgrep]
```

Steps that do not match are reported as skipped with the reason, so the output
shows what the host excluded rather than quietly omitting it. A `when` on the
phase itself skips everything inside it, and each of those steps is still
listed.

`spec.target.os` still names one distribution, and `validate` measures package
kinds against it — but a step whose `when` narrows the distribution is exempt.
The guard already says which machine that step is for, so `core-arch` above is
accepted even though the target is Fedora. A step with no such guard is still
checked, which is what catches a genuine mistake like an `apt` step in a profile
targeting Fedora.

## One profile, several machines

The same `when` rules select by hardware and by host, so a laptop and a desktop
can share a profile instead of each keeping a copy:

```yaml
steps:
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
    when: {chassis: laptop}
    spec: {packages: [power-profiles-daemon]}

  - name: cachyos-extras
    kind: pacman-packages
    when: {distribution: cachyos}      # CachyOS only; `arch` would match both
    spec: {packages: [cachyos-settings]}

  - name: workstation-only
    kind: pacman-packages
    when: {hostname: [tower, studio]}
    spec: {packages: [obs-studio]}
```

`fluxion facts` prints what each of these is on the machine in front of you, so
there is no guessing which word to write. A fact Fluxion could not detect
matches nothing, and a misspelt matcher is a validation error rather than a
guard that silently lets everything through.

## A base, and a file per machine

When the differences are more than a few guarded steps, keep them out of the
base altogether. A directory is one profile:

```text
~/dotfiles/fluxion/
  10-base.yaml        kind: WorkstationProfile
  20-cachyos.yaml     kind: ProfileOverlay, when: {distribution: cachyos}
  30-laptop.yaml      kind: ProfileOverlay, when: {chassis: laptop}
  hosts/tower.yaml    kind: ProfileOverlay, included by hostname
```

```yaml
# 10-base.yaml
apiVersion: fluxion.dev/v1alpha1
kind: WorkstationProfile
metadata:
  name: workstation
spec:
  include:
    - path: ./hosts/${host.hostname}.yaml
      optional: true
  phases:
    - name: packages
      steps:
        - name: cli
          pacman-packages: [git, zsh, fzf]
        - name: games
          pacman-packages: [steam]
```

```yaml
# 30-laptop.yaml
apiVersion: fluxion.dev/v1alpha1
kind: ProfileOverlay
metadata:
  name: laptop
spec:
  when: {chassis: laptop}
  phases:
    - name: packages
      steps:
        - name: cli                    # the base's step: packages are appended
          spec: {packages: [powertop]}
        - name: games                  # not on the laptop
          enabled: false
        - name: power                  # a step only laptops get
          pacman-packages: [tlp]
```

```bash
fluxion render -c ~/dotfiles/fluxion/   # the one profile this machine gets
fluxion apply  -c ~/dotfiles/fluxion/
```

To use it without `-c`, make `~/.config/fluxion/default.yaml` a symlink to
`10-base.yaml` and list the overlays in its `spec.include` instead of relying
on the directory. `examples/composed/` in the repository is this layout,
working.

## Removing what a distribution ships

Deleting a package from a profile never uninstalls it. Say that it should be
gone:

```yaml
- name: debloat
  kind: pacman-packages
  spec:
    state: absent
    packages: [cachyos-hello, nano]
```

`fluxion plan` lists these as `remove cachyos-hello`, `dry-run` shows the
`pacman -Rns` command, and a package that is not installed is simply left
alone.

## A third-party pacman repository on Arch or CachyOS

```yaml
phases:
  - name: update
    steps:
      - name: upgrade
        kind: system-update
        spec:
          packageManager: pacman

  - name: repositories
    dependsOn: [update]
    steps:
      - name: chaotic-aur
        kind: pacman-repository
        spec:
          server: https://cdn-mirror.chaotic.cx/$repo/$arch
          sigLevel: Required DatabaseOptional
          signingKey:
            # The repository's published key; check it against their site.
            fingerprint: 0123456789ABCDEF0123456789ABCDEF01234567
            keyserver: keyserver.ubuntu.com

  - name: packages
    dependsOn: [repositories]
    steps:
      - name: tools
        kind: pacman-packages
        spec:
          packages:
            - base-devel
            - chaotic-aur/paru     # pinned to the repository it comes from
            - xorg-fonts           # a group
```

`system-update` refreshes the installed keyrings and then upgrades, on every
apply. `pacman-repository` imports and locally signs the key, writes the
section into `/etc/pacman.conf` — keeping the previous file as
`/etc/pacman.conf.fluxion-backup` — and synchronises with `pacman -Syu`; when
the section is already as declared it does nothing. Packages are installed with
`--needed`, so a second apply changes nothing. Fluxion never runs `pacman -Sy`
on its own. `enabled: false` on a repository removes its section.

## A binary that is not packaged

Binaries are installed by [binstaller](https://github.com/worxbend/binstaller),
which reads its own profile. Fluxion points at it:

```yaml
- name: portable-tools
  kind: binstaller-profile
  spec:
    config: ./binstaller.yaml
```

```yaml
# binstaller.yaml
apiVersion: binstaller.io/v1alpha1
kind: BinaryDistributionProfile
spec:
  policy:
    # strict refuses missing checksums, mutable URLs, sudo symlinks and tar.xz.
    mode: strict
    appsDir: "${HOME}/.apps"
  plan:
    - name: kubectl
      kind: binary-tool
      spec:
        installDir: "${HOME}/.local/bin"
        download:
          url: https://dl.k8s.io/release/v1.30.2/bin/linux/amd64/kubectl
          checksum:
            algorithm: sha256
            value: c6e9c45ce3f82c90663e3c30db3b27c167e8b19d83ed4048b61c1013f6a7c66e
        executables:
          - path: kubectl

    # From an archive, name the exact member.
    - name: ripgrep
      kind: binary-tool
      spec:
        installDir: "${HOME}/.local/bin"
        download:
          url: https://github.com/BurntSushi/ripgrep/releases/download/14.1.0/ripgrep-14.1.0-x86_64-unknown-linux-musl.tar.gz
          checksum:
            algorithm: sha256
            value: 4cf9f2741e6c465ffdb7c26f38056a59e2a2544b51f7cc128ef28337eeae4d8e
          archive:
            type: tar.gz
            stripComponents: 1
            extract:
              files:
                - from: rg
                  to: rg
        executables:
          - path: rg
```

Fluxion hashes that file, so editing it re-runs the step. `fluxion lint` warns
if it is not in strict mode or if an entry declares no checksum.

## Docker, without hiding the repository in a shell step

Declare the repository and its key as typed data, so both are verified before
anything privileged happens:

```yaml
- name: docker-repo
  kind: rpm-repository
  spec:
    baseUrl: https://download.docker.com/linux/fedora/$releasever/$basearch/stable
    gpgKeyUrl: https://download.docker.com/linux/fedora/gpg
    checksum:
      algorithm: sha256
      value: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef

- name: docker
  kind: dnf-packages
  spec:
    packages: [docker-ce, docker-ce-cli, containerd.io]

- name: docker-service
  kind: systemd-unit
  spec:
    units:
      - { name: docker, enabled: true, state: started }

- name: docker-group
  kind: user-groups
  spec:
    groups: [docker]
```

Declaring the repository under `spec.sources` instead sets it up just before
the first dnf step that runs, whichever phase that is in. Use a step, as here,
when the ordering has to be yours.

The `user-groups` step raises a logout checkpoint on its own: `usermod -aG`
exits zero while your current session still lacks the group, which is why
`docker ps` keeps saying permission denied until you log out.

## AUR packages and Flatpak on a fresh Arch or CachyOS machine

Neither an AUR helper nor flatpak is there on day one, so the profile installs
both before it uses them:

```yaml
spec:
  sources:
    flatpak:
      - name: flathub
        kind: flatpak-remote
        spec:
          remote: flathub
          url: https://flathub.org/repo/flathub.flatpakrepo
          scope: user
          checksum:
            algorithm: sha256
            value: <sha256 of the descriptor>
  phases:
    - name: packages
      steps:
        - name: base
          kind: pacman-packages
          spec:
            packages: [git, flatpak]

        - name: aur-helper
          kind: aur-helper
          spec:
            helper: paru

        - name: aur-tools
          kind: aur-packages
          spec:
            packageManager: paru
            packages: [visual-studio-code-bin]

    - name: desktop
      dependsOn: [packages]
      steps:
        - name: apps
          kind: flatpak-packages
          spec:
            remote: flathub
            scope: user
            apps: [com.github.tchx84.Flatseal]
```

`aur-helper` installs paru from a pacman repository where one has it — CachyOS's
does — and builds `paru-bin` with makepkg on plain Arch. The `sources` entry is
not applied up front: it runs right before the `apps` step, by which time the
`base` step has installed flatpak.

`scope: user` keeps Flatpak entirely out of sudo. Use `scope: system` on both
the remote and the step to install for every account; that goes through sudo.

Fluxion shows no PKGBUILD for review — read a package's PKGBUILD before you
list it. See [`aur-packages`](../docs/config-schema.md#aur-packages).

## A step that should only run once

Give it something observable:

```yaml
- name: rustup
  kind: commands
  spec:
    commands:
      - "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y"
    probeCommand: "test -x $HOME/.cargo/bin/rustup"
```

Better still, use the typed kind, which pins the installer:

```yaml
- name: rustup
  kind: toolchain
  spec:
    kind: RUSTUP
    installScriptUrl: https://sh.rustup.rs
    sha256: 6c30b75a75b28a96fd913a037c8581b580080b6ee9b8169a3c0feb1af7fe8caf
    installArgs: ["-y", "--no-modify-path"]
    probeCommand: "test -x $HOME/.cargo/bin/rustup"
```

When upstream changes the script the run fails rather than executing bytes
nobody reviewed. Read the new script, update the digest, rerun.

## A shell change that needs a logout

```yaml
phases:
  - name: shell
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
```

Fluxion records what completed, stops cleanly, and prints the command to run
after logging back in (`Resume with: fluxion apply -c …`). That run skips what
is done and carries on behind the checkpoint.

## Secrets in a step's environment

Mark them, and Fluxion masks them everywhere — previews, live output, failure
text, and state:

```yaml
- name: private-registry
  kind: commands
  spec:
    commands:
      - run: "npm install -g @acme/tool"
        env:
          NPM_TOKEN:
            value: "${NPM_TOKEN}"
            sensitive: true
```

Names that look like secrets (`*_TOKEN`, `*_KEY`, `PASSWORD`, …) are treated as
sensitive without being marked.

`${NPM_TOKEN}` is resolved from the environment when the profile is read, so the
variable has to be exported before `validate` or `apply` — an unresolved one is
an error rather than an empty string. A `spec.vars` entry of the same name
would win over the environment; write `${env.NPM_TOKEN}` to say "the
environment's, always".

## Ordering work

```yaml
phases:
  - name: base
    steps: [...]

  - name: development
    dependsOn: [base]
    steps: [...]

  - name: desktop
    dependsOn: [base]
    steps: [...]
```

`development` and `desktop` both wait for `base` and are independent of each
other. If `base` fails, both are reported as blocked rather than run against a
machine that is not ready.

```bash
fluxion graph --format dot | dot -Tpng > phases.png
```
