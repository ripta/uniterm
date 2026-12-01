# A setuid program such as `top` cannot find the `xterm-ghostty` terminfo entry

**Status:** wont-fix 2026-11-29
**Resolution:** The user prefers a loud and clear failure. uniterm matches Ghostty here. Every fix considered trades the
visible `Error opening terminal` for a quieter surprise, so all of them are rejected for now. See "Triage 2026-11-29".
**Estimate:** medium; non-trivial decision. The fix is small in code, but the options below change `TERM` or the user's
shell differently, and none is clearly best. Reviewed 2026-11-28 against `TerminalLaunch.program` in
`Packages/UnitermKit/Sources/TerminalSurface/TerminalSession.swift`, which hard-codes the `ssh` case only.

## Observed

A hand check on 2026-11-28 ran `top` in a uniterm terminal. In a shell pane it printed this and exited:

```text
❯ top
Error opening terminal: xterm-ghostty.
```

In a "Terminal running a program" pane, `top` exited at once. `htop` ran in both.

## Cause

libghostty sets `TERM=xterm-ghostty` and points `TERMINFO` at the app's bundled database, `Contents/Resources/terminfo`.
The pinned Ghostty source does this in `src/termio/Exec.zig`, from the resources directory uniterm passes it. The
bundle holds `terminfo/78/xterm-ghostty`, and `/usr/bin/tput colors` with that `TERMINFO` prints `256`.

`/usr/bin/top` is setuid root (`-r-sr-xr-x root wheel`) and links the system `libncurses.5.4`. ncurses ignores
`TERMINFO`, `TERMINFO_DIRS`, and `~/.terminfo` for a setuid program. It reads only the system database in
`/usr/share/terminfo`, which has no `xterm-ghostty` and which SIP keeps read-only.

Reproduced outside the app, in a pty, with `TERM=xterm-ghostty` and `TERMINFO` set to the bundled folder:

- `/usr/bin/top` prints `Error opening terminal: xterm-ghostty.`
- A copy of the same binary without the setuid bit starts and draws its screen.

`htop` is not setuid, so it honors `TERMINFO`. Any other setuid curses program fails the same way. Ghostty itself has
the same limit, since the `TERM` and `TERMINFO` logic is libghostty's.

## Options

- Give known setuid programs `TERM=xterm-256color` in program mode, as `TerminalSession.program` already does for
  `ssh`. It does not help a shell pane, where the user types `top` at a prompt.
- Ship a shell-integration hook or a documented alias that runs setuid programs with `TERM=xterm-256color`. It covers
  the shell pane, but it adds behavior to the user's shell.
- Set `TERM=xterm-256color` for every terminal. Every program works, but programs lose what `xterm-ghostty`
  advertises, such as styled underlines and the Kitty keyboard protocol.
- Document it, and leave the fix to the user. One example is `alias top='TERM=xterm-256color top'`.

## Triage 2026-11-29

### Confirmed repro

`/usr/bin/top` is `-r-sr-xr-x root wheel`. `/usr/share/terminfo/78` has `xterm-256color` but no `xterm-ghostty`.
Run in a pty with `TERM=xterm-ghostty`, `/usr/bin/top` printed `Error opening terminal: xterm-ghostty.` and exited
with status 1.

The bundle does hold the entry. The app build copies libghostty's `terminfo` folder into the app's Resources, including
`terminfo/78/xterm-ghostty` (`uniterm.xcodeproj/project.pbxproj`). libghostty points `TERMINFO` at it. A setuid program
ignores `TERMINFO` by design, so no bundled copy can reach it.

### What Ghostty does

Ghostty v1.4.0, the pinned source, has no setuid handling. A setuid `top` fails in Ghostty the same way.

- `src/termio/Exec.zig` sets `TERM` from the `term` option, which defaults to `xterm-ghostty`, and sets `TERMINFO` to
  the bundled database. It falls back to `xterm-256color` only when the app has no resources folder.
- A Ghostty user can set `term = xterm-256color` for every terminal. uniterm does not expose that setting.
- The `sudo` shell-integration feature wraps `sudo` with `--preserve-env=TERMINFO`. It is off by default in Ghostty and
  in uniterm. It does not help a bare `top`.
- The `ssh-env` feature switches `TERM` to `xterm-256color` for `ssh`. uniterm turns it on, and its program-mode `ssh`
  case does the same.

uniterm sets the same `TERM`, the same `TERMINFO`, and the same shell integration
(`Packages/UnitermKit/Sources/TerminalSurface/TerminalConfig.swift`). Closing this bug keeps uniterm matched to Ghostty.

### Rejected options and their downsides

These are rejected for now. Each one goes past what Ghostty does. Each also replaces a loud failure with a quiet one.
The downsides below are reasoned, not tested.

- Shell hook that runs setuid programs with `TERM=xterm-256color`:
  - It changes what the user's commands mean. A `top` function can shadow the user's own alias or function, and
    `type top` reports something new. Ghostty's fish `sudo` wrapper steps aside when `sudo` is already a function,
    which suggests the clash is real.
  - It is hidden behavior in the user's shell. `TERM` reads differently inside `top` than at the prompt, which
    confuses debugging.
  - It still misses cases. Shells without integration, scripts, `sh -c`, and `env top` skip it. A fixed list misses
    any program not on it. A preexec check of whether each command resolves to a setuid file is shell-specific,
    fragile, and adds a file check to every command.
  - It layers on libghostty's shell scripts, so a Ghostty pin bump can break the fit silently.
- Per-program `TERM` list in program mode, beside the `ssh` case:
  - It does not cover the shell pane, where a user types `top` at a prompt.
  - The list goes stale. Whether `top` is the only setuid curses program macOS ships was not checked.
- Global `TERM=xterm-256color` for every terminal:
  - Every program loses what terminfo advertises beyond `xterm-256color`, such as styled underlines. The exact
    capability difference between the two entries was not checked. The Kitty keyboard protocol is mostly detected by
    a runtime query, so that loss may be smaller than the Options list above says.
  - It departs from Ghostty's default. Bug reports and advice written for Ghostty would describe a different setup.
- All three: uniterm would own a difference from Ghostty. Users moving between the two would see different `TERM`
  values, and upstream fixes and advice about `xterm-ghostty` would not fully apply.

### Workaround

A user who wants `top` in a uniterm shell can add this to their shell's startup file:

```sh
alias top='TERM=xterm-256color top'
```

The same pattern works for any other setuid curses program. A program-mode pane can run `env TERM=xterm-256color top`.
