# A drive that stops answering just before a driver starts freezes uniterm

**Status:** open
**Observed:** 2026-12-26
**Estimate:** medium to large; open design decisions are where the blocking work moves (off the main thread, or into a
child that changes folder and runs the program), and what the pane shows and offers while a start waits

## Observed

A driver starts in its launch folder. uniterm checks that folder through a lookup helper just before the start. The
drive can stop answering after that check and before the start. uniterm then stops responding until the drive answers.
The filing also said that unmounting the drive ends the freeze, which was not tried.

A driver's program can be on a drive that is not answering too, with a launch folder that is fine. Nothing looks at the
program before the start. uniterm then stops responding, and the drive may have stopped answering long before the start.

## Cause

`ExecDriverChannel.start` spawns the driver on the main thread. `ExecTransport.spawn` calls `posix_spawn`, which
changes into the folder and runs the program before it returns. See `begin(_:for:in:)` in
`Packages/UnitermKit/Sources/WindowKit/MainWindowController+Exec.swift`. The folder check in `start(_:on:decided:for:in:)`
just before it cannot cover a later stop, and it never looks at the program.

## Is it a bug?

Yes. P1 of `spec/adr/ADR-08-ui-responsiveness.md`, line 14, says the main thread never waits on work whose duration
uniterm does not bound. C1 allows only bounded work. UTERM-089 lists this under "ADR Deviations" as a run's best guess
that the user has not ruled on, so no decision accepts it.

The case that it is harmless holds in part for the folder. The kernel may still hold what the check just read, and then
the change of folder never asks the server. It does not hold for a folder whose cache has gone, or for the program.

## Repro

Run on 2026-12-29 in the test VM, with a temporary package test that was removed afterwards. It served an NFS share over
loopback, mounted it hard, and dropped its packets with `pfctl` for 15 seconds as each start went on. The start's own
folder lookup was held and then answered by the test, so the real helper was not used. A timer measured the longest gap
on the main thread.

| Case                                                        | Longest main thread gap |
|-------------------------------------------------------------|-------------------------|
| Folder on the share, opened just before, default cache      | 0.1 s, in 3 runs        |
| Folder on the share, mounted with `noac`                    | 16.0 s                  |
| Program on the share, local folder, default cache           | 16.0 s                  |
| Program on the share, local folder, mounted with `noac`     | 16.0 s                  |

In the runs with no gap, a `stat` that needed the server took 15.9 s, so the share was frozen. SMB, macOS 27, a real
server, and the app's own window were not tried.

## Fix

No fix is chosen. Both ways below change how a driver's channel starts.

- Spawn a local launcher that changes into the folder and runs the program itself, and reports a failure back. The main
  thread then touches no drive. It needs a new small executable, and a failed start is reported later than today.
- Spawn off the main thread. A start gains a state that close, revoke, and quit must handle, and a stuck spawn holds a
  thread of uniterm's that nothing can end.

Looking the program up in a helper before the start would only narrow the window.

Either way, the pane can now sit on a start that has not finished. What it says, and whether the user can give up on it,
is not decided. The regression test can hang a stand-in for the spawn step, or use the share above in the VM.
