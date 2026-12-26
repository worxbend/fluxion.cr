# Getting started

## Install

```bash
curl --proto '=https' --tlsv1.2 -sSfL https://worxbend.github.io/fluxion.cr/install.sh | sh
```

If `~/.local/bin` is not on your `PATH`, the installer says so and stops short
of editing your shell startup files. Adding the line yourself is one edit and
keeps Fluxion out of files it has no business touching.

## Your first profile

Start from the machine you are on:

```bash
fluxion generate --preset developer
```

That writes `~/.config/fluxion/default.yaml`, creating the directory, and
every command below finds it there without a flag. It is deliberately plain —
a starting point to edit, not a finished profile. Open it and change the
package list to what you actually want. `fluxion explain pacman-packages`
prints a kind's fields and an example without leaving the terminal.

A profile kept somewhere else — a dotfiles repository, say — is found as
`./fluxion.yaml` in the current directory, or through `FLUXION_CONFIG`, or
named with `-c`.

To see where a profile ends up, read
[`examples/cachyos-workstation/`](https://github.com/worxbend/fluxion.cr/tree/main/examples/cachyos-workstation):
a whole workstation — packages, toolchains, Flatpak applications, dotfiles,
fonts — in a dozen short files, with a README that walks through running it
on a fresh install.

If you use zsh, bash or fish, load the completions once:

```bash
source <(fluxion completion zsh)   # in ~/.zshrc, after compinit
```

## The loop

```bash
fluxion validate   # would this run at all?
fluxion lint       # is it a good profile?
fluxion doctor     # is this host ready?
fluxion dry-run    # what would it do?
```

`validate` reports every problem at once, each with its path in the profile
and the line of the file it is on:

```
error spec.phases[0].steps[0].spec.packages[2]: package name contains unsafe shell characters: bad name
        at line 15, column 35
error spec.phases[0].steps[1].kind: unsupported step kind 'dnf-package'
        at line 17, column 11
        Did you mean 'dnf-packages'?
```

When the dry run says what you expect:

```bash
fluxion apply
```

## Rerunning

Run it again whenever you like:

```bash
fluxion apply
```

`apply` asks the machine before it does anything, and skips what is already
there. A second run of an unchanged profile executes nothing; add a package
and only that package is installed; remove one by hand and it comes back.
Commands that Fluxion has no way to check run once and are remembered — give
the step a `probeCommand` if you want the machine asked instead.

`fluxion apply --force` runs everything regardless.

## Seeing where you are

```bash
fluxion status            # everything
fluxion status --missing  # just what is left
fluxion diff              # only what differs from this machine
fluxion diff --exit-code  # for a script: 0 in sync, 10 when something differs
```

When a run fails, the failing command and the end of its output are printed
under the item, and the whole run — every line every command printed — is in
the log whose path closes the summary (`~/.local/state/fluxion/runs/`).

## Starting from an existing machine

If your machine is already set up and you want a profile describing it:

```bash
fluxion import all                 # writes ~/.config/fluxion/default.yaml
fluxion import all --output - | less
```

That is one complete, valid profile: the packages you installed explicitly —
on Arch split into a `pacman-packages` step and an `aur-packages` step for
what no repository provides — and your Flatpak apps. `fluxion diff` on the
same machine reports nothing to do. Prune it heavily — an import lists
everything, including things you installed once to try and never used again.
