# Port status

**Superseded.** This file tracked the Crystal port against the Java
behavioural spec in this directory. The port is finished and the product has
since moved past the spec on purpose, so nothing here is kept up to date
except the list of divergences below, which is still the record of where and
why the two implementations differ.

For the current state of things:

- what Fluxion does — `README.md` and `docs/`;
- what changed since the last release — `CHANGELOG.md`;
- what is proven, by which test, and what is not — `docs/quality.md`.

The gaps this file used to list, and what became of them:

| Gap, as recorded at 0.4.2 | Now |
|---|---|
| No sudo session; each command ran `sudo -n` by itself | `apply` asks once, up front, and keeps the session alive. `docs/privileges.md`; e2e `sudo-password-session`, `password-sudo-whole-workstation`. |
| No password prompt in the terminal UI | sudo asks on the ordinary screen after the selector and before the run view. e2e `tui-apply-journey`, `sudo-password-refusals`. |
| `.zip` and `.tar.xz` not handled in-process | Unchanged, and narrower than it sounded: Fluxion's own extractor reads `tar.gz` only and is used for one thing, unpacking the release assets of the tools it delegates to. Binaries a profile installs are `binstaller-profile`'s business, archive format included. |
| Wiki not published | Unchanged: the pages are in `wiki/`; see `wiki/README.md`. |

Three larger departures from the Java behaviour are not in the list below
because they are the product now, not footnotes to a port: `apply` converges
by default instead of running everything, profiles are parsed strictly, and
phases run in declared order. `CHANGELOG.md` describes each.

## Deliberate divergences from the Java implementation

- One vocabulary throughout: phases and steps, where the Java version had
  jobs and modules. The flags are `--phase` and `--from-phase`.
- `import` emits a complete profile rather than a bare fragment, so the output
  validates and previews without hand-editing a header onto it.
- Colour is automatic and honours `NO_COLOR`.
- State schema numbering continues from the Java version's 7, so a machine that
  has run both never sees a version go backwards.
- `file-writes` items have no `sudo` flag. Privilege is derived by
  `Installer#privilege_for` from the destination's parent directory rather than
  declared per item, so a profile cannot ask for a privileged write into a
  directory it can already write, nor opt out of `sudo` for `/etc`.
- **apt probe argv** (`executor.md`, probe table, apt package). The format is
  `${Status}|${Version}\n`, not tab-separated: the shell runner turns every
  control character except a newline into a space, so the tab never reached
  the probe (d26a299). Installed means state `installed`, flag `ok`, and want
  `install` or `hold`, so a package held with `apt-mark hold` counts as
  installed (d6f0caf); the Java version only accepted `install ok installed`.
- **flatpak probe argv** (`executor.md`, probe table, flatpak). It lists every
  installed ref, `["flatpak","list","--columns=application"]`, without
  `--app`, so the runtime refs a flatpak step installs (OBS plugins, GL
  drivers, theme extensions) are found after their install (7430ef4).
- **gpg key inspect argv** (`executor.md`, GPG keys). It adds
  `--homedir <throwaway dir>`: with `--no-options` gpg will not create a
  missing `~/.gnupg`, so every read failed on a fresh account (c34113b).
- **prompt-logout** (`executor.md`, phase finish; `cli.md`, exit mapping). A
  completed prompt-logout phase is recorded as completed and `apply` exits 75,
  the checkpoint code, instead of 0 (4254ceb). The restart event is only
  emitted when an item of the phase ran; a phase whose items were all skipped
  or were only asserts completes like any other and the run carries on
  (d699c4a). The Java version emitted `restartRequired` after every completed
  prompt-logout phase and stopped with exit 0.
- **owed logout** (`executor.md`, phase finish; state schema). A prompt-logout
  phase that changed the host and then failed or was cancelled is listed under
  `pendingLogout` in the state file, still schema 8 because the field is
  optional. The run that completes the phase asks for the logout even when
  every item is skipped by then, and clears the entry; a phase that owes one
  is never skipped whole. The Java version had no such record.
- **probeCommand over new typed probes** (`executor.md`, probe table). The
  cargo `tool-packages`, `sdkman-packages` and `system-setting` probes step
  aside for a step that declares `probeCommand`, which answered for those
  kinds alone before they existed.
- **binstaller pin** (`core-domain.md`, tool pins). binstaller is pinned to
  v0.5.0, not v0.2.0: v0.2.0 aborts on GNU `@LongLink` tar headers, which
  current zig releases carry (8065313).

## Conventions

See `CLAUDE.md` and `docs/development.md`. The four spec documents here are
where the port started; consult `docs/` for what is true today.
