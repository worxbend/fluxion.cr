# What is tested, and how far to trust it

Three kinds of evidence stand behind Fluxion, and they are not worth the same.
This page says which behaviour has which, so that "it is tested" never has to
be taken on faith.

| Evidence | What it shows | What it cannot show |
|---|---|---|
| **End to end** — a scenario under `e2e/scenarios/` | The real binary did the thing to a real Arch or CachyOS system, as an ordinary user with sudo, and a second apply then did nothing. | Anything a container does not have: hardware, a desktop session, a reboot. |
| **Unit spec** — `spec/` | Fluxion builds the argv it should and reads a result the way it should, against a fake shell runner. | Whether that argv does what was meant on a real system. That gap is how most of the bugs fixed since 0.4.2 got in. |
| **Nothing** | — | Listed at the end of this page, on purpose. |

Every scenario runs the same pipeline unless it says otherwise: `validate`;
`dry-run`, with a snapshot of the packages, pacman's log, and every file under
`/etc`, `/usr/local`, `/opt` and `$HOME` before and after to prove it changed
nothing; `apply`; the scenario's assertions; `apply` again, with proof that
nothing executed and nothing changed; then `status` and `diff`, which must
report no drift. So "applied in a scenario" below always includes "and
converged". [`e2e/README.md`](../e2e/README.md) is the reference.

Arch and CachyOS are the only systems anything is applied on. That is the
most important sentence on this page; see [Other
distributions](#other-distributions).

## Proven end to end

126 scenarios. 124 run on every `./dev e2e`, on CachyOS and with `--os arch`
on plain Arch; two are `HEAVY` and run when named. Names are directories
under `e2e/scenarios/`.

### The whole workstation

| Proven | Scenario |
|---|---|
| `examples/cachyos-workstation/` validates and dry-runs on a fresh system, in the order its parts are listed, asking binstaller, dotbot and the font installer for their own plans, and changes nothing | `cachyos-workstation-dry-run` |
| The same profile applied start to finish in a container booted with systemd: packages from every group, enabled units, git identity, Oh My Zsh from its pinned installer, with its plugins at their commits, seven pinned toolchain installers, sixteen cargo tools, eight SDKMAN candidates, twelve binstaller binaries with their five root symlinks, fonts, dotfile links, TPM and its plugins, eight Flatpak applications, OBS Studio and its ten plugins, login shell and groups; an interactive zsh reading the linked `~/.zshrc` finds the tools; a second apply runs only `system-update`; no drift | `cachyos-workstation-apply` (HEAVY) |
| The shipped Arch example: its packages and Flatpak phases | `example-arch-apply` (HEAVY) |
| …and its tooling and finalisation phases, on every run | `example-arch-tooling-applies` |
| The shipped examples load on a real host; the Arch one previews cleanly; the composed directory selects the right overlays | `examples-validate`, `example-arch-dry-run`, `example-composed-directory`, `tools-shipped-example-configs` |
| A whole bootstrap on **one typed password**, with a credential that expires in twelve seconds: pacman, an AUR helper built and used, an AUR package, binstaller with a root symlink, a script that calls sudo, a root command, a file under `/etc`; no prompt on the second apply | `password-sudo-whole-workstation` |

What the container run of the workstation leaves out is listed under [Not
proven](#the-workstation-profile-on-the-owners-machine).

### Convergence and state

| Proven | Scenario |
|---|---|
| A second apply executes nothing; a package removed by hand comes back; drift is reported, then repaired | every scenario's `reapply` and `drift` stages; `drift-is-reported-and-repaired` |
| A command with no probe runs once, then is skipped on state | `commands-without-probe-run-once`, `commands` |
| Editing one command or script of a step runs that one and not the others; a local script file's bytes, arguments and environment count | `one-off-items-are-tracked-one-by-one`, `scripts-rerun-only-what-changed` |
| `creates` and `unless` are asked of the host, so a machine set up by hand has nothing to do | `guarded-commands-on-a-set-up-machine` |
| `status`, `diff` and `plan` agree with what `apply` is about to do after an edit | `diff-sees-changed-content`, `diff-exit-code` |
| State is on disk as each item finishes: `kill -9` mid-run loses nothing that completed | `kill-9-mid-run-keeps-state` |
| Two profiles keep separate state; a second apply of the same profile is refused while the first runs | `two-profiles-keep-separate-state`, `concurrent-applies-are-refused` |
| `system-update` runs on every apply and is never recorded | `system-update-runs-every-apply` |

### Orchestration

| Proven | Scenario |
|---|---|
| Phases run in declared order where `dependsOn` allows; a failed phase blocks its dependents; `continueOnError` does what it says | `phases-keep-their-declared-order`, `continue-on-error` |
| An `interrupt` checkpoint stops with exit 75 and the next apply carries on; it does not mask a failure, and is not used up by a failed run | `interrupt-checkpoint-resumes`, `checkpoint-does-not-mask-failure`, `checkpoint-waits-for-a-clean-run` |
| A `prompt-logout` phase asks once; a dry run carries on past it | `prompt-logout-asks-once` |
| `confirm` items are asked for before anything runs | `confirm-is-asked-for-before-anything-runs` |
| A `when` on a command sees a tool installed earlier in the same run, or in an earlier one | `when-guard-sees-tool-installed-this-run`, `when-guard-sees-earlier-install` |
| Exit codes, and what a failed run prints | `apply-exit-codes`, `apply-failure-diagnostics`, `failing-script-shows-its-output` |
| A profile for another distribution is refused; `apply` as root is refused without `--allow-root`, and through `sudo` even with it | `apply-refuses-foreign-profile`, `apply-as-root` |

### Privileges and the terminal

| Proven | Scenario |
|---|---|
| The password is asked for once, before anything changes, and the session outlives sudo's timeout | `sudo-password-session`, `password-sudo-whole-workstation` |
| A wrong password, Ctrl-C at the prompt, and no terminal each end with exit 77 and nothing changed — no state directory, no run log | `sudo-password-refusals` |
| Root work the up-front check has to see for itself: a file handed to another owner, sudo in a script, in quotes, by path; and what must *not* cost a password: a comment, a converged root-only file | `password-sudo-root-need-is-seen` |
| Ctrl-C at a running command stops at a safe boundary with state saved and a resume command | `ctrl-c-on-a-terminal` |
| A command that stops to read the terminal is ended in seconds; one suspended on purpose is not; a timeout kills the whole process tree | `stuck-commands-are-stopped`, `password-sudo-whole-workstation`, `timeout-kills-the-whole-tree` |
| A secret in the `env` of a `sudo` item is not on sudo's command line or in its log | `script-with-sudo-env-and-shebang` |

### pacman, the AUR, Flatpak

| Proven | Scenario |
|---|---|
| Install, `--needed`, groups, `repo/name`, a missing package, conflicting packages | `pacman-packages`, `pacman-groups-and-qualified-names`, `pacman-missing-package`, `pacman-conflicting-packages` |
| `state: absent`, including a provided name and a group | `packages-state-absent`, `packages-absent-provided-name-and-group` |
| A declared package installed as a dependency is kept when its dependent is removed | `pacman-declared-dependency-is-kept` |
| A failed `-Syu` blocks the installs after it; stale sync databases are recovered from | `pacman-failed-upgrade-blocks-installs`, `pacman-stale-sync-database` |
| A live `db.lck` is waited for, a stale one fails fast | `pacman-live-db-lock`, `pacman-stale-db-lock` |
| `system-update`, with and without the upgrade | `pacman-system-update`, `pacman-system-update-refresh-only` |
| `pacman-repository`: editing `pacman.conf`, signing keys, `SigLevel`, an unsigned remote refused, an unreachable server, a section with no database | `pacman-repository-edits`, `pacman-repository-signed`, `pacman-repository-siglevel`, `pacman-repository-rejects-unsigned-remote`, `pacman-repository-unreachable`, `pacman-sources-section` |
| An AUR helper from a repository (CachyOS) and built with makepkg (Arch); packages through paru and yay; a helper or a package that is missing | `aur-packages-paru`, `aur-packages-yay`, `aur-helper-missing`, `aur-package-not-found` |
| Flatpak in both scopes, removal, a remote added only when needed, flatpak not installed | `flatpak-scopes`, `flatpak-state-absent`, `flatpak-sources-lazy`, `flatpak-not-installed` |

### Files, units, accounts, git

| Proven | Scenario |
|---|---|
| `file-writes`: content, mode, owner, drift, a missing parent, unquoted modes and scalars; a sudoers drop-in is validated before it is written | `file-writes`, `file-writes-drift`, `file-writes-missing-parent`, `file-writes-unquoted-scalars`, `file-writes-sudoers-is-validated` |
| `systemd-unit` under a real systemd: enabled and started, disabled and stopped, masked, a user unit, a unit written by the same profile; and the answer when systemd is not PID 1 | `systemd-unit-states`, `systemd-units-and-timezone`, `systemd-unit-from-file-writes`, `systemd-not-booted` |
| `system-setting`: timezone, locale, the RTC and NTP switches | `system-settings`, `systemd-units-and-timezone` |
| `user-groups` and `default-shell` on the real account; a missing group; a shell not in `/etc/shells` | `accounts-groups-and-shell`, `user-groups-missing-group`, `default-shell-unlisted` |
| `git-config`, including a key with several values; `git-repo` at a pin, and what it refuses | `git-config`, `git-config-multiple-values`, `git-repo-pinned`, `git-repo-refuses` |

### Commands, scripts, installers, delegated tools

| Proven | Scenario |
|---|---|
| A command starts from its own directory and `PATH`, with `SIGPIPE` at its default | `commands-start-like-a-shell-would` |
| Interpolation is kept out of shell strings | `interpolation-escapes-and-shell` |
| rustup, then cargo tools, in one run; an installer's exports reach later steps | `rustup-then-cargo-packages`, `installer-exports-reach-later-steps` |
| SDKMAN for real, with two versions of one candidate | `sdkman-candidates` |
| Oh My Zsh leaves `~/.zshrc` alone and pins its plugins | `oh-my-zsh-keeps-zshrc-and-pins-plugins` |
| binstaller, nerd-fonts-installer and dotbot-go, fetched at their pinned digests and run: plans, overlays, a failing shell directive, a refused plan | `tools-resolution-order`, `tools-binstaller-profile`, `tools-nerd-fonts`, `tools-dotfiles-overlay`, `tools-dotfiles-shell-failure`, `tools-dry-run-refused-plan`, `tools-full-list-dry-run` |
| Loading a profile sources none of the user's shell files | `read-only-commands-source-nothing` |

### Reading a profile

| Proven | Scenario |
|---|---|
| Strict parsing: unknown fields and kinds, wrong types, duplicate keys, a malformed `when`, an undefined variable, fields nothing reads; skipped steps are still checked | the eight `validate-*` scenarios |
| The compact syntax; composition from documents, overlays, includes and a per-host file; ambiguity refused; an overlay for another host validated in company it can keep | `compact-profile`, `compose-documents-and-overlays`, `compose-overlays-for-other-hosts`, `compose-rejects-ambiguity`, `include-per-host` |
| `when` on host and hardware facts, as far as a container has them | `when-host-facts`, `when-hardware-facts` |
| Where a profile is looked for; a symlinked one | `config-discovery`, `symlinked-profile` |
| The committed JSON Schema matches the binary and accepts the shipped examples | `schema-for-editors` |

### The other commands, and the terminal UI

| Proven | Scenario |
|---|---|
| `generate`, `import` (and that what it writes reports no drift on the machine it came from), `doctor`, completions, `--help` on subcommands | `first-run-generate`, `generated-profiles-validate`, `import-round-trip`, `doctor-arch-readiness`, `shell-completions`, `cli-read-only-commands` |
| An apply through the terminal UI on a pty, with password sudo: selector, the password prompt between selector and run view, a checkpoint with exit 75, resume, `--phase` and `--from-phase` | `tui-apply-journey` |
| What is left on the ordinary screen after the UI closes, for a converged, a failing, a paused, a resumed, a backed-out and a dry run | `tui-run-report` |

## Proven only by unit specs

Real code, real assertions, never run against a real system. Treat each as
"probably right".

| Behaviour | Spec | Why there is no scenario |
|---|---|---|
| `dnf-packages`, `apt-packages`, `zypper-packages`, `rpm-repository`, `apt-repository`, `zypper-repository`, `gpg-key` | `spec/executor/`, `spec/config/examples_spec.cr` | The harness has Arch and CachyOS images only. |
| `tool-packages` through pipx, uv, npm, `go install` and snap, and a moved version pin for each | `spec/executor/convergence_spec.cr`, `spec/core/package_manager_spec.cr` | Only the cargo-binstall backend is applied for real. |
| `manual` and `shell-reload` steps | `spec/executor/step_executor_spec.cr` | No scenario applies one. |
| Keyrings refreshed before every `-Syu` path | `spec/executor/step_executor_spec.cr` | Needs an expired keyring, which no fixture has. |
| The AUR helper's own pacman installs recover from stale databases; `.sig` files are kept away from `pacman -U` | `spec/executor/aur_spec.cr` | |
| paru and yay run under `C.UTF-8`, and lock messages are still recognised | `spec/executor/lock_wait_spec.cr` | The images have no translated pacman. |
| nvm is sourced again when its default Node changes | `spec/executor/run_environment_spec.cr` | Tested with a stand-in `nvm.sh`; no scenario installs Node through nvm. |
| A `probeCommand` that times out reads as unknown | `spec/executor/probe_spec.cr` | |
| The sudo keepalive picks the shortest of several timeouts, and a run says when its session was lost | `spec/executor/sudo_session_spec.cr` | The keepalive itself is proven end to end; losing it mid-run is not. |
| A second Ctrl-C that arrives between two commands waits for the clean stop | `spec/cli/apply_spec.cr` | The window is too short to hit on purpose. |
| `Resume with:` carries `--phase` and the other flags | `spec/cli/apply_spec.cr` | Scenarios see the plain line only. |
| The numbers in the terminal UI's footer | `spec/tui/execution_screen_spec.cr` | The UI repaints changed cells; a pty capture cannot be read back as numbers. |
| `virtualization` on a virtual machine and on bare metal; `hostname` with a domain | `spec/host_hardware_spec.cr`, `spec/config/condition_parser_spec.cr` | Every container answers `container`. |
| `pin` exits 10; executor notices shown without `--show-output`; `lint` wording | `spec/cli/` | |
| State written by the Java implementation is read | `spec/state/store_spec.cr` | |
| Every shipped example parses; every YAML example in `docs/config-schema.md` parses; parsers read exactly the keys the schema declares | `spec/config/examples_spec.cr`, `docs_examples_spec.cr`, `schema_reads_spec.cr` | These are the right tool for the job, not a gap. |

## Not proven

### Other distributions

Nothing is applied on Fedora, Debian, Ubuntu or openSUSE. Their examples
validate on an Arch host and parse in a spec; their package managers and
repository kinds have argv specs and nothing else. Before 0.4.2 the same was
true of pacman, and applying it for real found dozens of faults. Expect the
same there.

### The workstation profile on the owner's machine

The container run is as close as a container gets. It is not the machine.

- **A machine that is already set up.** Every scenario starts from a fresh
  image. The first `apply` of `examples/cachyos-workstation/` on a workstation
  the scripts provisioned has never been done. What should happen is known in
  pieces — `guarded-commands-on-a-set-up-machine`, the drift scenarios, the
  `--asexplicit` marking — and not as a whole. `dry-run` it first and read it.
- **The real checkout.** The scenario uses `e2e/fixtures/system-bootstrap`, a
  copy with the font list cut from 42 families to 3, stand-ins for most
  linked files, and three `do;` loops in `arch/install.conf.yaml` corrected to
  `do`. With the real file as it was copied, dotbot exits 1 and the `dotfiles`
  phase fails (`tools-dotfiles-shell-failure` pins exactly that).
- **48 of the 56 Flatpak applications**, switched off in the container for
  disk space (`hosts/e2e.yaml`). Every id was checked to exist on Flathub;
  only the eight in `productivity` and `news-and-health` were installed.
- **Password sudo on a terminal with this profile.** The heavy scenario runs
  with passwordless sudo and no terminal; the one-password run is proven with
  a smaller profile.
- **A long run.** The sudo session is proven to outlive a twelve-second
  credential over a run of about a minute, not a default credential over an
  hour of downloads.
- **Hardware and the session**: NTP (`timedatectl set-ntp`), starting
  `docker.service` and `libvirtd.service`, building the `v4l2loopback` module,
  real `gsettings` (a stub records the calls), the Intel GPU package.

### What a container cannot show

- A logout, a login, a reboot. A scenario "resumes" by running `apply` again
  in the same session.
- A desktop session: the session bus, polkit (the reason Fluxion uses sudo
  for system-scope Flatpak), running a Flatpak application.
- `chassis: laptop`, `gpu: nvidia` or `intel`, `virtualization: vm` or `none`
  as read from real hardware. The container reports the host's GPU and
  `container`.
- Kernel modules, DKMS, firmware, bootloaders. Fluxion has no kind for the
  last two; a profile that needs them uses `commands`.

### The terminal UI

Two scenarios drive it on a pty and read what is printed after it closes.
Not covered: what it draws (only short fragments are matched while it runs),
the `R` resume key, the themes and `FLUXION_ASCII`, resizing, a failed item's
details inside the UI, and its behaviour on a slow or narrow terminal.

### Smaller things

- That a converged `binstaller-profile` still applies cleanly with GitHub
  unreachable. An attempt to reproduce a failure was inconclusive.
- That `binstaller-profile` notices an edited lock file. The code hashes it;
  nothing tests it.
- That scratch directories cannot be raced. They are created exclusively;
  no test tries to win the race.
- An upgrade from a 0.4.2 state file. `default.state.json` is not migrated by
  design; that a machine converges cleanly afterwards is expected from how
  probing works, and untested.
- `arm64`. Everything here ran on `x86_64`.
- The release workflow, `site/install.sh` against a real release, and the CI
  workflow as edited for this release: none has run since the changes.
- Cold-cache timings. Every measured run had the pacman package cache warm.

## Known rough edges

True of the product today, and deliberate or unresolved rather than untested.

- On a terminal, the first Ctrl-C reaches a command running under sudo
  directly, so that item fails at once with exit 130 while an unprivileged
  one is allowed to finish. The run still stops cleanly. `ctrl-c-on-a-terminal`
  pins the behaviour; `docs/privileges.md` explains it.
- The up-front root check reads shell text. A `sudo` assembled at run time, or
  inside a script fetched from a URL, is not seen; the item then fails within
  seconds with an explanation naming `sudo: true` and
  `spec.policy.requireSudo`.
- A command that is one process, stopped by a signal, cannot be told from one
  waiting at a prompt, and is ended.
- `user-groups` accepts `logoutCheckpoint` and `checkpointMessage` and does
  nothing with them; use `restartPolicy: prompt-logout` on the phase.
- Nothing runs `systemctl daemon-reload` or restarts a unit when a
  `file-writes` step changes its unit file.
- A `tool-packages` snap whose channel pin moves is not refreshed.
- TPM plugins added to `.tmux.conf` after the first apply are not installed by
  the workstation profile; install them from tmux.
- `ctrl-c-on-a-terminal` is timing-dependent: it types Ctrl-C the instant a
  line appears. It has been seen to fail about once in eleven runs on a
  heavily loaded machine, with two different symptoms, and to pass when run
  again.
- `cachyos-workstation-apply` runs `system-update` twice, minutes apart,
  against a rolling release. If a mirror publishes an update to an installed
  package in between, `reapply:pacman-unchanged` fails. That is the
  distribution moving, not Fluxion.

## The last full run

Measured once, on one `x86_64` CachyOS machine with a warm pacman package
cache, on the commit that merged the work described in `CHANGELOG.md` under
*0.5.0* (`6f23da1`). Numbers go stale; the commands do not.

| Command | Result |
|---|---|
| `./dev all` | format, lint and build clean; 1951 specs, 0 failures, 1 pending; 124 scenarios passed on CachyOS, none failed, none excused |
| `./dev e2e --os arch` | 124 passed on Arch, none failed, none excused |
| `./dev shellcheck` | clean |
| `./dev e2e cachyos-workstation-apply` | passed in 14 minutes. First apply: 179 changed, 4 unchanged, 12 skipped, 0 failed, exit 75 for the logout. 223 assertions held after it and again at the end. Second apply: 1 changed (`system-update`), 182 unchanged, exit 0. No drift. |
| `./dev e2e example-arch-apply` | passed in 3 minutes |

The two `HEAVY` scenarios ran on CachyOS only, and three commits earlier
(`b85f15a`); nothing under `src/`, the harness or the examples' YAML changed
in between. Of the 179 items the first apply of the workstation changed, 31
were `pacman -D --asexplicit` for listed packages that were present only as
dependencies.

## Keeping this page true

A change in behaviour comes with a spec, and with a scenario when it changes
what happens on a real machine. When a row moves from one section to another
— a unit-only behaviour gets a scenario, a gap is closed — move it here in the
same change. A scenario that fails because Fluxion is wrong stays as written
and lists the failing checks under `KNOWN_BUGS`; there are none at present.
