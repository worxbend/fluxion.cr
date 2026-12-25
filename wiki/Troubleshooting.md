# Troubleshooting

## "Refusing to apply as root"

Run it as yourself. Fluxion escalates per step, and there is no safe way to
drop back to your account for the steps that must not be root-owned — a
dotfiles checkout or a `~/.cargo` created by root is a mess to unpick.

```bash
fluxion apply          # yes
sudo fluxion apply     # no
```

## "explicit confirmation required; re-run with --yes"

A step declared `confirm`. Fluxion does not prompt for these in either mode: a
run that waits for input is a run that hangs unattended in CI or under a
timeout.

```bash
fluxion apply --yes
```

Read the dry run first — `confirm` is there because someone thought the step
warranted it.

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

Fluxion could not answer whether it is installed — usually the probe command is
missing, or the step has no observable footprint.

Unknown is not missing. Fluxion will not reinstall on the strength of a failed
check. Add a `probeCommand` to make it answerable:

```yaml
- name: cargo-tools
  kind: commands
  spec:
    commands: ["cargo install --locked eza"]
    probeCommand: "command -v eza"
```

`fluxion lint` flags steps that need one.

## "no executor for step kind"

The profile uses a step kind this build does not implement. Check `fluxion
kinds` and your Fluxion version.

## A phase is "blocked"

One of its dependencies failed. Fluxion does not run a phase whose prerequisites
did not complete, because the result would be misleading.

```bash
fluxion status --failed
```

Fix the failing phase, then rerun with `--skip-already-installed`; the work that
succeeded is not repeated.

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

Resetting state does not uninstall anything. It only forgets, so the next run
re-probes.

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
