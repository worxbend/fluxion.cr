# Privileges

Fluxion runs as you. The steps that need root get it through `sudo`, and
nothing else does. This page is the whole model: when a password is asked
for, where it goes, what happens where nobody can type one, and what a
timeout or Ctrl-C does to a command that is running as root.

Everything here is pinned by scenarios that run in real CachyOS containers
with a user whose sudo wants a password: `sudo-password-refusals`,
`sudo-password-session`, `password-sudo-whole-workstation`,
`password-sudo-root-need-is-seen`, `stuck-commands-are-stopped`,
`ctrl-c-on-a-terminal` and `apply-as-root` under `e2e/scenarios/`.

## One password, once, before anything changes

Before `apply` runs a single step it works out which of the *selected* steps
need root — after `--phase` and `--from-phase`, and in the terminal UI after
the selector. Then:

| Situation | What happens |
|---|---|
| Nothing selected needs root | sudo is never touched. |
| sudo runs commands without a password (a `NOPASSWD` rule, or a credential still cached from a `sudo` you typed) | Nothing is asked. |
| sudo wants a password and there is a terminal | Fluxion says which steps need root, then sudo asks, once. |
| sudo wants a password, no terminal, `SUDO_ASKPASS` names a helper | sudo gets the password from the helper (`sudo -A`). |
| sudo wants a password and there is neither | The run stops with exit code **77**, before changing anything. |

A wrong password three times, or a sudoers policy that keeps no session,
also ends in exit 77; Ctrl-C at the prompt ends in 130. In every one of these
no step has run — not even the unprivileged ones — and no state was written.

The password is typed into sudo's own prompt, on the terminal. Fluxion starts
`sudo -v`, steps aside, and looks at the exit status; it never reads, stores,
logs or forwards the password. In the terminal UI the prompt appears on the
ordinary screen between the selector and the run view, and the UI does not
read the keyboard while it is up.

`dry-run`, `plan`, `status`, `diff`, `doctor` and `apply --dry-run` never
ask for a password and never change anything through sudo. The one thing
they use it for is looking: `doctor` runs `sudo -n true` to report whether a
password would be needed, and the others do the same — once, and only when
the profile holds a file that cannot be read without root — to decide how to
answer for it; see [Files only root can read](#files-only-root-can-read).

### What counts as needing root

Read from what a step would actually run, not declared per kind:

- any command Fluxion itself runs through sudo — package managers, `chsh`,
  `usermod`, `timedatectl`, `systemctl` at system scope, a `commands` item
  whose argv starts with `sudo`, a script with `sudo: true`;
- `file-writes` that the writer itself would need root for: a destination in
  a directory you cannot write, a file to be handed to another `owner`
  wherever it lands, an existing file that is not yours, or a `backup` of a
  file you cannot read;
- repository and key steps, which write under `/etc` and `/usr/share`;
- `aur-helper` and `aur-packages`: makepkg, paru and yay run as you and call
  `sudo pacman` themselves when the build is done;
- shell text of your own that calls `sudo`: `run: "sudo systemctl …"`, an
  inline script, or a script *file* the profile names — the file is read. It
  runs as written, and finds the session alive. `sudo` counts wherever it is
  a word of its own: inside quotes (`bash -c "sudo …"`), by path
  (`/usr/bin/sudo`), assigned to a variable (`SUDO=sudo`). So do the tools
  that call it for themselves: `yay`, `paru`, `makepkg -s` / `-i`. A line
  that is only a comment is not read;
- a delegated tool whose own config asks for root: a `binstaller-profile`
  config with a `sudo: true` symlink, a dotbot config whose `shell:` commands
  call `sudo`. The config is parsed as YAML for that — a commented-out
  `sudo: true` is no key — and not interpreted beyond it.

This is reading, not running, and it errs towards asking. It cannot see a
`sudo` in a script fetched from a URL, or one put together when the script
runs; and `doas` or `pkexec` have credentials of their own that the sudo
session does not cover. For those, see
[A prompt nobody saw coming](#a-prompt-nobody-saw-coming).

Only work that is still to do counts. `apply` asks the same questions it will
ask item by item — the probe where there is one, state where there is not —
so a machine that already matches its profile is not asked for a password to
find that out, and neither is a second `apply` whose one root command ran the
first time. `--force` runs everything again, and asks again.

#### Files only root can read

A `file-writes` destination that only root can read (mode `0600`, owner
root), or that sits in a directory only root can search (`/etc/sudoers.d` on
Arch), cannot be compared with what the profile declares without root.
Becoming root just to look would mean a password on every `apply` of a
machine that already matches, so Fluxion does not:

- where sudo would ask for a password, the record of having written the file
  — for the same content, mode and owner — answers instead. `apply` skips
  the item as `already applied (recorded …; only root can read …)`, and
  `status`, `diff`, `plan` and `dry-run` report it as applied `from state`;
- what can be seen without reading the file still is: a changed mode, owner
  or size is drift, reported as such and repaired (which asks for the
  password, once);
- where sudo runs commands without asking — a `NOPASSWD` rule, a credential
  still cached from a `sudo` you typed, or an `apply` that holds a session
  because another step needs root — the file is compared as root
  (`sudo -n stat`, `sudo -n sha256sum`), by the reports as well;
- `apply --re-probe` trusts no record: it asks for the password and compares.
  That is the way to have such a file checked for an edit that left its size
  alone.

A file like that which no apply has recorded is still to do, and asks.

`spec.policy.requireSudo` overrides the answer in both directions. `true`
asks up front even when no step visibly needs root — for a command that
reaches sudo in a way no reading of the profile finds: a script that
downloads and runs another, a `sudo` assembled at run time. `false` never
asks: each `sudo -n` then stands or falls by your sudoers rules alone, which
is what you want when `NOPASSWD` covers exactly the commands the profile runs
and nothing else.

### A prompt nobody saw coming

A command Fluxion runs is never handed the terminal: its input is closed, and
it runs outside the terminal's foreground group. If one opens the terminal
anyway to ask for something — a `sudo` that was not foreseen, with no
credential cached; `ssh` or `gpg` wanting a passphrase — the kernel stops it
there. The prompt would be on the screen with nothing reading what is typed
at it.

Fluxion notices within a couple of seconds, ends the command and everything
it started, and fails the item with exit code 149 and the reason:

```text
    ▸ assembled-at-run-time ... ✘ failed (exit 149)
        The command stopped to read from the terminal, which Fluxion does not
        hand to the commands it runs — most often a password prompt (sudo,
        ssh, gpg). …
```

One process of a command stopped while the rest of it runs on is not taken
for this: that is a `kill -STOP` from another shell, and it is left to be
continued. A command stopped as a whole, or one that is a single process,
cannot be told from one waiting at a prompt and is ended like one.

Do not type a password at such a prompt: the terminal would echo it. Give the
item `sudo: true`, or set `policy.requireSudo: true`, and the password is
asked for once, before the run, where it belongs. Without a terminal there is
nothing to stop at: sudo fails by itself with `a terminal is required` (or
`a password is required`), and the run's closing lines name the item and say
the same two ways to have the password asked for up front.

## The session lasts as long as the run

Every privileged command is `sudo -n -- <resolved target> …`. `-n` means no
command can ever stop to ask; it relies on the credential sudo cached when
you typed the password. sudo forgets that after `timestamp_timeout` (five
minutes by default), so Fluxion renews it in the background for the whole
run — three times per timeout, at most a minute apart — and stops when the
run ends, however it ends. The timeout is read from `sudo -n -l`; where
sudoers lists more than one (a global `Defaults` and a stricter one for your
account), the shortest is the one renewed against. A forty-minute download cannot lose it, and an
AUR helper that calls `sudo` at the end of a long build finds it valid.

The credential is not revoked afterwards. It expires by sudo's own clock, as
it would after any `sudo` you typed yourself.

### Limits, which are sudo's own

- **`timestamp_timeout=0`** in sudoers means sudo caches nothing, so there
  is no session to keep. Fluxion notices right after the password is
  accepted and stops (exit 77) rather than failing step by step. Allow a
  non-zero timeout for the account, or give it a `NOPASSWD` rule.
- **The credential belongs to the terminal** you ran Fluxion on
  (`tty_tickets`, sudo's default). Commands Fluxion starts keep that terminal
  for exactly this reason, so their own `sudo` calls are covered too.
- **Without a terminal** — the `SUDO_ASKPASS` route — sudo keys the
  credential to the parent process instead. The commands Fluxion runs are
  covered; a `sudo` called from *inside* a script or an AUR helper is not,
  and fails. Use a terminal, or `NOPASSWD`, for profiles that need that.
- **`NOPASSWD` for some commands only.** `sudo -n true` is how Fluxion asks
  "would a command run", and such an account answers no. On a terminal you
  are asked for the password as usual; without one, set
  `policy.requireSudo: false`.
- If the session is lost anyway mid-run — `sudo -k` from another shell, a
  policy that refuses the renewal — the affected items fail with sudo's own
  `a password is required`, and the run's closing lines say the session
  ended and that running again finishes them. Nothing prompts in the middle
  of a run.

## Stopping a privileged command

A command that outruns its timeout, or that you interrupt, is stopped
together with everything it started, whoever owns it:

1. **SIGINT** first, to the whole process tree — what Ctrl-C would have
   sent. This is the signal package managers clean up on: `pacman` killed
   with SIGTERM mid-download leaves `/var/lib/pacman/db.lck` behind and every
   later pacman fails on it; interrupted, it rolls back and removes the lock.
   A package manager gets 60 seconds to finish the package it is on, anything
   else 5.
2. **SIGTERM** for what ignored that, then 5 seconds.
3. **SIGKILL**.

`sudo` stays signalable by the user who started it and passes SIGINT and
SIGTERM on to its command. What the kernel will not let you signal —
root-owned children of that command — is signalled through `sudo -n kill`,
which the run's session allows. If something still survives, the item's
failure says so and names the pids.

Ctrl-C comes in three strengths:

| Press | Effect |
|---|---|
| once | The run stops after the current item. State and a resume point are saved. |
| twice | The current item's command is stopped as above; the run then ends the same clean way. Exit 130. |
| three times | Fluxion exits at once. |

A second press that finds no command running — the run is between two
commands and about to stop anyway — waits for that clean stop instead of
exiting; the one after it exits.

In the terminal UI `q` and Ctrl-C do the first two; there is no third.

In plain mode on a terminal, a Ctrl-C is the terminal's as well as Fluxion's.
A command of your own leads a process group of its own and does not hear it:
the first press lets it finish, as the table says. A command running through
`sudo` stays in the terminal's foreground group, as it would under a shell,
so the first press reaches it directly — `pacman` rolls back and releases its
lock, the item fails with exit 130 — and the run ends the same clean way,
with state and a resume point saved.

## Running Fluxion as root

| How | Result |
|---|---|
| `sudo fluxion apply` | Refused, exit 2. It would set up root's account while you meant your own. Run it as yourself. |
| `fluxion apply` in a root login | Refused, exit 2, unless… |
| `fluxion apply --allow-root` in a root login | Applies the profile to root itself: `HOME` is root's, user-level steps land there, and privileged commands run directly, without sudo — which need not even be installed. For container images and fresh installs. AUR helpers refuse to run as root. |

Read-only commands are never refused. Under `sudo` they look at root's
account — root's config path, root's state — not yours.

## Checking beforehand

`fluxion doctor` reports what `apply` would find, without prompting:

```text
[pass] sudo   ready, no password needed right now
[pass] sudo   apply will ask for your password once, on this terminal
[pass] sudo   apply will get the password from SUDO_ASKPASS
[warn] sudo   needs a password, and there is no terminal and no SUDO_ASKPASS: …
```
