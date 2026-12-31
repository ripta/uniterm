# A drive that stops answering just before a driver starts freezes uniterm

**Status:** open
**Observed:** 2026-12-26
**Purpose:** an exec driver is a program the user attaches to one pane to drive its applet, per `docs/glossary.md` line
25 and `spec/proposals/UTERM-004-control-and-trust.md`, "Control modes and exec drivers", line 41
**Reach:** a user who chooses Run or Restart on a pane whose driver has its program or its folder on a network drive
that stops answering. `runExecDriver` leads to `start`, `begin`, `ExecDriverChannel.start`, and `ExecTransport.spawn`
**Estimate:** large; open design decisions are where the blocking work moves (off the main thread, or into a child that
changes folder and runs the program), and what the pane shows and offers while a start waits. A second reading on
2026-12-30 added three: whether approval is checked again after the new wait, when the run becomes live, and whether a
stuck start may outlast a close or a quit. See "Critique 2026-12-30"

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

## Triage on 2026-12-30

The code still reads as the cause says. `start` waits for the folder lookup at line 465 of
`MainWindowController+Exec.swift`, and `begin` calls `channel.start()` at line 698. `ExecTransport.swift` adds the change
of folder at line 170 and calls `posix_spawn` at line 181. The repro above was not run again.

No user answer, accepted ADR, or Decision Log entry settles either open call. What records the present behavior:

- `spec/proposals/UTERM-089-folder-and-file-lookups-run-in-a-helper-uniterm-can-end.md` lines 143-146, under "ADR
  Deviations", is marked a run best guess that the user has not ruled on.
- Line 1013 of the same file is an As built note that names this gap.
- Line 1680, in its Decision Log, is marked a run best guess. It checks the folder again before the start to narrow the
  window. It does not choose a fix.
- The same proposal's user decisions of 2026-12-25 on a pane that waits for a drive, and on a waiting file open with
  Cancel, cover lookups. They do not cover a driver's start.

`ExecLaunchWaitTests` holds the folder lookups before a start. No test found asserts that the spawn may block the main
thread.

Recommendation, not a decision:

1. Spawn a launcher from uniterm's own bundle. It covers both the folder and the program, and leaves no thread of
   uniterm's stuck. It must keep the driver's process group and registration, and report a failed start. Whether
   SIGKILL ends a launcher stuck on a dead drive was not checked.
2. While a start has not answered after a short wait, say in the pane that the drive is not answering, and offer a way to
   give up that ends the launcher.

A fix would touch `ExecTransport.swift`, `ExecDriverChannel.swift`, `MainWindowController+Exec.swift`, their tests, and
for the launcher a new target with its build, bundle, and `scripts/ui-test-map.txt` entries.

## Critique 2026-12-30

A second reading upheld the report, by reading the code. The repro was not run again.

It is not by design. UTERM-091, which is accepted, leaves a driver's start where it is and says "It has a bug file of
its own", at line 190. Its M6 only records the call, at line 316. That defers this bug and does not accept the freeze.
The triage above did not cite it.

Three design calls that moving the start forces:

- Whether approval is checked again after the new wait, and what ends a pending start. `start` checks the grant, the
  controller's cover, and the folder with no suspension before `begin`, at lines 459-465 and 480-515 of
  `MainWindowController+Exec.swift`. A slow launcher could change folder and run after the grant ended or the folder
  was replaced.
- When the run becomes live. `begin` sets the owner, the grant, and `.running` before `channel.start()`, near line 698,
  and a throw undoes them. A failure that arrives late needs its own report and its own undo.
- Whether a stuck launcher or thread may outlast a close and a quit.

One correction to "Cause". "Nothing looks at the program before the start" holds for a bare executable only. A
package's interpreter gets `stat` and `access` off the main thread, at lines 123-139 of
`MainWindowController+ExecPackage.swift`, and a native entry runs from a verified copy. For an interpreter, only the
later window is left.

Related bugs:

- [Reading a driver package on a dead drive](20261227-reading-a-driver-package-on-a-dead-drive-holds-a-shared-thread.md)
  is separate. It holds a shared thread and not the main thread, earlier in the same Run.
- [uniterm cannot finish quitting while a read is stuck on SMB](20261228-uniterm-cannot-finish-quitting-while-a-read-is-stuck-on-smb.md)
  bears on where the work moves. A spawn off the main thread that is stuck on SMB might stop a quit too. That bug shows
  it for reads only. It also saw a stuck lookup helper not hold uniterm, which favors a launcher.

Not checked: whether SIGKILL ends a stuck launcher, and whether a stuck `posix_spawn` holds a quit on SMB.
