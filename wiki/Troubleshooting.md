# Troubleshooting

## Start here

```bash
fluxion doctor
```

It checks what makes a run fail before the run does — a pacman lock an
interrupted run left behind, an uninitialised or outdated keyring, stale
package databases, a full disk, an unreachable mirror, a command a step needs
— and prints the fix under each finding.

When an item fails, the command that failed and the end of its output are
printed under it. Everything else that run printed is in its log; the path is
the last line of the summary, and the logs live in
`~/.local/state/fluxion/runs/`.

## "No profile found"

Fluxion looked for the file `FLUXION_CONFIG` names, then `./fluxion.yaml` in
the current directory, then `~/.config/fluxion/default.yaml`, and found none.
Create one with `fluxion generate` (a starter) or `fluxion import all` (what
this machine already has), or name yours with `-c`.

## "Refusing to apply as root" / "Refusing to apply through sudo"

Run it as yourself. Fluxion asks sudo for your password itself, once, when a
step needs root, and there is no safe way to drop back to your account for
the steps that must not be root-owned — a dotfiles checkout or a `~/.cargo`
created by root is a mess to unpick.

```bash
fluxion apply          # yes
sudo fluxion apply     # no
```

In a real root login that means root — a container build, a fresh install —
`fluxion apply --allow-root` applies the profile to root's own account.

## "N steps need root, but sudo needs a password and there is nowhere to ask for it" (exit 77)

sudo wants a password and Fluxion has no terminal to let it ask on: a cron
job, a CI step, a pipe from another tool. Nothing was changed. Either run it
from a terminal, set `SUDO_ASKPASS` to an askpass helper, or give the account
a `NOPASSWD` sudoers rule. `fluxion doctor` tells you beforehand which of
these a given shell is in.

## "sudo accepted the password but does not cache it"

Your sudoers sets `timestamp_timeout=0`, so every privileged command would
ask again and no session can be kept. Allow a non-zero timeout for the
account, or use a `NOPASSWD` rule.

## "unable to lock database" after an interrupted run

Should not happen: a command Fluxion gives up on, or that you interrupt, is
sent SIGINT first so pacman rolls back and removes its lock. If a pacman was
killed some other way, check that none is running (`pgrep -a pacman`) and
remove `/var/lib/pacman/db.lck`.

## "1 item declares `confirm` and runs only with --yes"

A step declared `confirm`. Fluxion does not prompt for these in either mode: a
run that waits for input is a run that hangs unattended in CI or under a
timeout. `apply` says so before it starts — exit 2, the items named, nothing
changed — instead of failing when it gets to one. An item that is already in
place is not asked about.

```bash
fluxion apply --yes
```

Read the dry run first — `confirm` is there because someone thought the step
warranted it.

## "unknown field"

Fluxion rejects any key it does not read, at every level of the profile, and
names the path, the line and the likely intended spelling:

```text
error spec.phases[1].dependson: unknown field 'dependson'
        at line 24, column 7
        did you mean 'dependsOn'?
```

A profile that validated on an older version may trip this: the key was being
ignored all along. Either it is a typo — in which case the profile has been
doing something other than what it says — or it sits at the wrong level, such
as a `timeoutSeconds` on a `commands` step's `spec` rather than on the item.
`docs/config-schema.md` lists what each mapping accepts.

The same goes for a field that is known but cannot apply where it is written.
`args` beside `argv` or `run`, a second spelling of the command on one
`commands` item, and `sudo`, `timeout` or `when` on a `shell-scripts` spec
that lists `scripts` were all read by nothing; each is now an error that says
where the field belongs.

## "Refusing to apply: this profile targets ..."

A step that would run here installs with a package manager this distribution
does not have. Guard it with `when: {distribution: ...}` so the profile says
which machine it is for, or pass `--allow-foreign-steps` if you really mean it.
`fluxion doctor` shows the same thing as a failing `target os` check.

## A step is skipped and should not be (or the reverse)

`fluxion facts` prints every value `when` is judged against on this machine.
`fluxion plan` lists each skipped entry with the unmet requirement, for example
`when.gpu is intel, needs amd`.

## "references unresolved variable"

A `${name}` that nothing defines. If the text is meant to reach a file or a
program literally — a dotfile line like `export PATH="${HOME}/bin:${PATH}"` —
write it as `$${...}`. In a shell string (`run`, a `commands` string, an inline
script) `${...}` is left to the shell and needs no escape.

## "Checksum mismatch", or "is not the one this profile pinned"

The bytes served are not the bytes your profile pinned. Either upstream
republished the artifact, or something is wrong.

Fluxion fails closed on purpose, and nothing was run. For an installer script
(`toolchain`, `oh-my-zsh`, a `shell-scripts` URL) the message names both
digests:

```
the script at https://sh.rustup.rs is not the one this profile pinned
  pinned sha256: 6c30b75a…
  served sha256: ebecdaf4…
```

Read the new script — `curl -fsSL <url> | less` — and once you are satisfied
it is the one you want, re-pin:

```bash
fluxion pin -c profile.yaml          # everything that changed, in one list
fluxion pin -c profile.yaml --write  # rewrite the digests in the profile
```

Installers behind a mutable URL change with every upstream release. Pointing
the step at a tagged copy of the script instead
(`https://raw.githubusercontent.com/<org>/<repo>/<tag>/install.sh`) makes the
digest stable until you choose to move the tag.

For a downloaded binary or key, download the artifact yourself, check it
against the project's published checksum, and update the profile only once you
have satisfied yourself the new bytes are the ones you want.

## "cargo is not installed", right after installing rustup

It should not happen any more: a tool an earlier step installed into
`~/.cargo/bin`, `~/.local/bin` or another per-user directory is on `PATH` for
the rest of the run. If a tool lives somewhere else, declare it on the step that
installs it with `exports.path` — see "What later steps can see" in the
[schema](../docs/config-schema.md).

## A script hangs until its timeout

Scripts run with stdin closed and in a process group of their own, so one that
waits for an answer — or runs `sudo` and needs a password it cannot ask for —
cannot be answered. Give the installer its non-interactive flag (`-y`,
`--yes`, `--unattended`), and use `sudo: true` on the item rather than calling
`sudo` inside it. When the timeout does run out, the command and everything it
started are stopped.

## "Signature was not made by the configured allowed signer"

`gpg` verified a signature, but from a different key than your profile trusts.

This is exactly the case a bare `gpg --verify` misses: it exits zero for a
signature made by any key it happens to have. Check whether the project rotated
its signing key, and update `allowedSignerFingerprint` deliberately.

## An item shows as "unknown"

Fluxion could not answer whether it is installed — usually the tool the probe
asks is missing. The detail says which.

Unknown is not missing: `status` and `diff` do not report it as work to do.
`apply` does run such an item — it has a probe, so it is safe to repeat, and
an earlier success says nothing about a host that cannot be asked. A step
with nothing to look for at all is a different case: it is reported from
state, and a `probeCommand` makes it answerable:

```yaml
- name: cargo-tools
  kind: commands
  spec:
    commands: ["cargo install --locked eza"]
    probeCommand: "command -v eza"
```

`fluxion lint` notes the steps that have none.

For `dotfiles-apply`, `nerd-fonts` and `binstaller-profile` the reason says
which it was: the tool could not be downloaded (`could not ask dotbot: Could
not fetch …`), the tool rejected the config (`could not plan this config: …`
followed by the tool's own last line), or the tool printed a plan Fluxion does
not recognise — usually a different version of it on `PATH`.

## "failed to prepare dotbot: Could not fetch …"

The delegated tools (`dotbot`, `nerd-fonts-installer`, `binstaller`) are
downloaded from GitHub releases the first time a step needs one, and this
machine could not reach it. Nothing was changed. Either run `fluxion tools
install <tool>` when the network is back — after that it is cached and no
later run needs the network for it — or install the tool yourself and put it
on `PATH`, where Fluxion prefers it.

## A dotfiles step fails with "Command […] failed"

dotbot runs `shell:` directives with `/bin/sh`. A command written for zsh
(`for i in {1..9}; do; …; done`, with its `do;`) is a syntax error there.
The links are already made by then; fix the command in the dotbot config and
apply again.

## "skipped: enabled, but not started: systemd is not running here"

`systemctl` is installed but systemd is not PID 1 — a container, a chroot, an
image build. Enabling a unit is only symlinks, so that part was done; starting
it needs a running manager. Nothing failed: apply the same profile on the
booted machine and the unit is started. `system-setting` items are skipped for
the same reason, since `timedatectl`, `hostnamectl` and `localectl` all talk to
services systemd starts.

## "… has uncommitted changes and is at 1ff3208, not 7bdb7ca"

A `git-repo` destination is a checkout of the right repository at a different
commit, and tracked files in it have been edited. Fluxion moves a clean
checkout to the pinned commit but will not move one that would lose work.
Commit or stash the changes — or, if they are meant to stay, take the entry out
of the profile.

The neighbouring refusals mean what they say: "is a clone of something else"
(the `origin` remote is another URL) and "exists and is not a git repository"
(a directory with other files in it). Neither is touched.

## "… is not listed in /etc/shells"

`default-shell` names an executable that is not a registered login shell.
Install the shell's package — on Arch `zsh` registers `/bin/zsh` and
`/usr/bin/zsh` — and use one of the paths `/etc/shells` lists.

## "no executor for step kind"

The profile uses a step kind this build does not implement. Check `fluxion
kinds` and your Fluxion version.

## A phase is "blocked"

A phase it depends on failed: a step declared `continueOnError: false` did
not succeed there, or the phase itself set `execution.continueOnError: false`.
Fluxion does not run a phase whose prerequisites did not complete, because the
result would be misleading. A failed item in a step that tolerates failures —
one package of a list, by default — blocks nothing.

```bash
fluxion status --failed
```

Fix what failed, then run `fluxion apply` again; the work that succeeded is
not repeated.

## The TUI does not appear

It needs a real terminal on both stdin and stdout. In CI, a pipe, or a build
tool, Fluxion falls back to plain output automatically — a UI nobody can see
would just be a hang.

Force plain output with `--no-tui`.

## Colours in a log file

There should not be any: colour is disabled automatically when stdout is not a
terminal. `NO_COLOR=1` disables it everywhere, and `--no-color` does it for one
run.

## State looks wrong

```bash
fluxion state show           # what was recorded
fluxion state forget --item git --step core-tools --type package
fluxion state reset --force  # start over
```

State is one file per profile, named for the profile's `metadata.name`;
`fluxion state path` prints it. Resetting it does not uninstall anything. It
only forgets: the next run still asks the machine about everything it can
check, and runs once more the commands it cannot.

A package you deleted from the profile stays installed and shows up in
`status` and `diff` as **state-only**: a record of something Fluxion applied
once and is no longer asked for. It does not count as a difference. Declare
the package again with `state: absent` to have it removed, or drop the record
with `fluxion state forget --item NAME`.

## "\<name\> has not been synced yet"

The registry is configured but has never been cloned — usually because it was
added with `--no-sync`, or the first clone failed.

```bash
fluxion registry sync <name>
```

If the clone itself fails, test the URL directly with `git ls-remote <url>`.
Fluxion disables terminal prompting for every git call, so an authentication
problem fails immediately instead of hanging; the fix is in your ssh agent or
credential helper, not in Fluxion.

## "Several registries are configured and none is the default"

With more than one registry, commands refuse to guess:

```bash
fluxion registry list
fluxion remote-ls work                 # name one for a single command
fluxion registry install x --registry work
```

Adding a registry with `--default` marks it permanently. The first registry you
add becomes the default automatically.

## "\<file\> has local edits"

You edited an installed configuration, and the registry has a different version.
Nothing is overwritten until you choose:

```bash
fluxion registry status                   # which side moved
fluxion registry publish                  # keep yours, send it upstream
fluxion registry install <id> --force     # take theirs, losing your edits
```

## "changed both locally and upstream"

Both copies moved, and Fluxion will not merge them for you:

```bash
fluxion registry show <id> > /tmp/upstream.yaml
diff /tmp/upstream.yaml ~/.config/fluxion/registries/<registry>/<id>.yaml
```

Fold one into the other, then publish or force-install. See
**[Registries](Registries)**.

## "resolves outside the registry"

An entry in the manifest points at a symlink leading out of the repository.
Confinement is re-checked against the resolved path, because the manifest
cannot see where a symlink goes. This is the registry's problem to fix: entries
must be real files inside `profiles/`.
