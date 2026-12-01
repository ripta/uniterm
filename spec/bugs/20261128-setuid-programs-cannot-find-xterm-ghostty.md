# A setuid program such as `top` cannot find the `xterm-ghostty` terminfo entry

**Status:** open
**Estimate:** medium; non-trivial decision. The fix is small in code, but the options below change `TERM` or the user's
shell differently, and none is clearly best. The decision is which behavior wins: a per-program `TERM` list that misses
the shell pane, a shell hook that adds behavior to the user's shell, a global `TERM` downgrade that drops
`xterm-ghostty` features, or documentation only. Reviewed 2026-11-28 against `TerminalLaunch.program` in
`Packages/UnitermKit/Sources/TerminalSurface/TerminalSession.swift`, which hard-codes the `ssh` case only. The repro in
this file was not rerun in this unattended pass.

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
