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

Declaring the repository under `spec.sources` instead runs it as a prelude,
before any dnf step in any phase. Use a step, as here, when the ordering has to
be yours.

The `user-groups` step raises a logout checkpoint on its own: `usermod -aG`
exits zero while your current session still lacks the group, which is why
`docker ps` keeps saying permission denied until you log out.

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
    installScriptUrl: https://raw.githubusercontent.com/rust-lang/rustup/1.28.2/rustup-init.sh
    sha256: 17247e4bcacf6027ec2e11c79a72c494c9af69ac8d1abcc1b271fa4375a106c2
    installArgs: ["--profile", "minimal", "--no-modify-path"]
```

It is skipped once `~/.cargo/bin/rustup` exists, and when upstream changes the
script the run fails rather than executing bytes nobody reviewed. `fluxion pin`
prints the digest for a new step and rewrites it after you have read a change.

## Porting a script full of `curl … | sh`

A typical bootstrap script installs a dozen tools by piping installers into a
shell. Each line becomes one of three things.

**A package, where the distribution has one.** On Arch and CachyOS that covers
most of them, needs no pin, and is updated with the system:

```yaml
- name: cli-tools
  kind: pacman-packages
  spec:
    packages: [rustup, cargo-binstall, uv, starship, pnpm, helm, kustomize, pyenv, python-poetry, go]
```

**A `toolchain` step**, for what should come from upstream. Tools they install
are on `PATH` for the steps that follow, in the same run:

```yaml
- name: rustup
  kind: toolchain
  spec:
    kind: RUSTUP
    installScriptUrl: https://raw.githubusercontent.com/rust-lang/rustup/1.28.2/rustup-init.sh
    sha256: 17247e4bcacf6027ec2e11c79a72c494c9af69ac8d1abcc1b271fa4375a106c2
    installArgs: ["--no-modify-path"]

- name: cargo-binstall
  kind: toolchain
  spec:
    kind: GENERIC
    installScriptUrl: https://raw.githubusercontent.com/cargo-bins/cargo-binstall/v1.31.0/install-from-binstall-release.sh
    sha256: 6e4d2df1a14d00bab151248fca123d1dea1d3bc72f333879684947c741e34d68
    creates: ~/.cargo/bin/cargo-binstall

- name: rust-cli
  kind: tool-packages
  spec:
    backend: cargo-binstall
    packages: [eza, lsd, fd-find, ripgrep, just, sd, procs, du-dust, bottom]

- name: sdkman
  kind: toolchain
  spec:
    kind: SDKMAN
    installScriptUrl: "https://get.sdkman.io?rcupdate=false"
    sha256: "0000000000000000000000000000000000000000000000000000000000000000"  # fluxion pin --write

- name: jvm
  kind: sdkman-packages
  spec:
    packages: [java, gradle, maven, sbt, scala]

- name: nvm
  kind: toolchain
  spec:
    kind: NVM
    installScriptUrl: https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh
    sha256: 2d8359a64a3cb07c02389ad88ceecd43f2fa469c06104f92f98df5b6f315275f
    env:
      PROFILE: /dev/null        # do not edit my shell startup files
```

`GENERIC` covers any other installer that takes its options as arguments or
environment variables (`starship`, `uv`, `pnpm`, `juliaup` has its own kind).
Give it `creates:` so it is skipped once installed, and whatever flag stops it
asking questions.

**A `shell-scripts` item**, for an installer that is not a shell script or needs
more than arguments — Poetry's is Python, Miniforge's is a self-extracting
archive that must be told `-b`:

```yaml
- name: go
  kind: shell-scripts
  spec:
    scripts:
      - name: go-1.26.5
        script: ./scripts/install_golang.sh
        creates: ~/.go/bin/go
    exports:
      path: ["~/.go/bin"]        # so `go install` steps after this one find it
```

`fluxion pin -c profile.yaml` then tells you, in one list, which installers
changed upstream since you pinned them.

## Oh My Zsh with your own zshrc and plugins

```yaml
- name: oh-my-zsh
  kind: oh-my-zsh
  spec:
    revision: 85eb471f60886ff4344dc7ede65b247640ccb287
    sha256: 3f9f1b6269deddc51cdcab2a689f54821e6e62c24401f970de4bfafad328b2ef
    plugins:
      - url: https://github.com/zsh-users/zsh-syntax-highlighting
        ref: 0c549153c86faeac6078497c9c34a4abb11da001
      - url: https://github.com/zsh-users/zsh-autosuggestions
        ref: 85919cd1ffa7d2d5412f6d3fe437ebdbeeec4fc5
```

An existing `~/.zshrc` — your dotfiles' symlink included — is kept, the login
shell is not touched, and plugins you cloned by hand are moved to the pinned
commit as long as they have no local changes. The order relative to
`dotfiles-apply` does not matter. `fluxion pin --upgrade --write` moves the
commits forward when you want newer plugins.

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

Fluxion records what completed, prints the resume command, and stops cleanly.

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
an error rather than an empty string.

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
