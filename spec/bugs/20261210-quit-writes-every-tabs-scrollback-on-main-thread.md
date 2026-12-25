# Quitting writes every shell tab's scrollback on the main thread

**Status:** open
**Triaged:** 2026-12-12 (part fixed; what is left may be by design, which the user decides; see "Triage 2026-12-12,
second run")
**Estimate:** small; one decision left, and it is the user's. Each tab's writes are already capped, at 1 MiB of text
and 8 MiB of command marks. Before them, a tab with command marks is walked over its whole primary screen, bounded by
Ghostty's 50 MB default and not by 1 MiB. So the question is whether a quit may do that bounded work for each tab on
the main thread. See "Triage 2026-12-12, second run".
**Found:** 2026-12-10, by the critic that checked the fix for
`20261207-terminal-restore-reads-scrollback-files-on-main-thread.md`

## Observed

A quit saves the scrollback of every shell tab of every terminal pane before the app exits. The save runs on the main
thread. Each tab's text is as large as what the terminal held, so the quit takes longer with more tabs and with more
text in each. The app cannot draw or answer the user during that time.

This is the write side of the restore read that was fixed on 2026-12-10. The restore now reads off the main thread.
The quit still writes on it.

## Cause

`TerminalApplet.willQuit()` in `Packages/UnitermKit/Sources/TerminalApplet/TerminalApplet.swift`, near line 880, loops
over the tabs. For each one it reads the session's whole scrollback and calls `ScrollbackStore.write`.

`ScrollbackStore.write` in `ScrollbackStore.swift`, near line 19, does this for each tab:

- It creates the folder and sets its permissions.
- It calls `removeStaleFiles()`, which lists the folder.
- It writes the whole text with `Data.write(to:options: .atomic)`.
- It sets the file's permissions.

ADR-08's Decision says "The main thread may do local work whose duration uniterm bounds, such as a write of a known,
small size." This write's size is neither known nor small.

Two points are not checked.

- No cap on a tab's scrollback was found in uniterm. libghostty's scrollback limit may bound the text. Whether it does,
  and at what size, was not read.
- No recorded decision was found that accepts a wait at quit. `saveForQuit` already waits on the layout write on the
  main thread, so a wait at quit may be intended. ADR-08's rationale speaks of a user who "cannot type, close, or
  cancel", and a user who has quit asked for none of those.

## Repro

Not run.

1. Open a terminal pane with many shell tabs, and fill each tab's scrollback.
2. Quit, and sample the main thread.
3. Expected: the main thread does no write whose size uniterm does not bound.
4. Actual, by the code: the sample shows `ScrollbackStore.write` under `willQuit`, once for each tab.

## Fix

Not settled. Each option needs a design call.

- **Write off the main thread, and wait for it with a bound.** The quit hands the texts to a worker and waits up to a
  stated time. A write that misses the bound loses that tab's scrollback. The call is the bound, and what the user
  sees when it is missed.
- **Bound the text.** Cap what a tab saves at a known size, so the write meets ADR-08 as it stands. The call is the
  size, and which end of the scrollback is kept.
- **Record that a quit may wait.** Amend ADR-08, or note a deviation, to say the quit path may block on local writes.
  This rewrites the contract instead of meeting it, and only the user decides it.

Reading the session's scrollback text must stay on the main thread in every option, since the terminal surface is
owned there. Whether that read is itself bounded depends on the same unchecked scrollback limit.

The repeated `removeStaleFiles()` call is a smaller cost. One call for each quit would do, in place of one for each
tab.

## Triage 2026-12-12

Outcome: still a bug by the code trace, and it needs a design call. The `Validation:` line is removed, since the trace
is deterministic. No run was made.

The trace holds. `AppDelegate.applicationWillTerminate` calls `layoutPersistence?.saveForQuit()`. That calls
`windows.prepareLayoutForQuit()`, which calls each applet's `willQuit()` on the main thread. `TerminalApplet.willQuit()`
(line 886) calls `ScrollbackStore.write` once for each shell tab. The write is unbounded by uniterm. No scrollback limit
is set anywhere in the repo, so libghostty's default applies. That default was not read.

Why the fix is not trivial:

- Moving the write off the main thread gains nothing a user sees. `saveForQuit` then waits for it, as it already waits
  on `waitForWrites` for the layout. The main thread stays blocked until the write ends. The layout-save fix of
  2026-11-22 has the same shape, so quit waiting on a write has precedent. Its win was that ordinary saves left the
  main thread. Here the only path is quit.
- A real gain needs a bound, and a bound drops scrollback past it. ADR-08 asks a design that waits to name its bound.
  The bound and the loss are user-visible.
- Capping a tab's text has the same visible loss, and picks which end of the scrollback is kept.
- Whether a quit may wait at all is ADR-08's to settle. Only the user amends it.

Non-trivial decisions: the wait bound and the behavior past it, the cap size and which end is kept, and whether ADR-08
needs an amendment for quit.

One cheap piece is trivial. `removeStaleFiles()` can run once per quit, not once per tab. It does not settle the bug.

## Triage 2026-12-12, second run

Outcome: part fixed, and the rest stays open for one decision.

Two facts above are wrong, and they change the estimate.

- A tab's saved text is capped. `ScrollbackText.limit` in `TerminalSurface/ScrollbackReplay.swift` is 1 MiB, and
  `ScrollbackText.prepared` keeps the newest whole lines under it. `GhosttySurfaceView.scrollbackText()` returns only
  prepared text. So "Bound the text" under "Fix" is already how the code works, with the size and the kept end chosen.
- So each write has a known size. The text is at most 1 MiB, and a tab with command marks writes a second file of at
  most 8 MiB. A tab that has not started writes what a restore read, which a quit wrote under the same caps.

What was fixed: the folder work that ran once for each tab. `ScrollbackStore.write` set the folder's permissions and
listed it for stale files at every call. The list grows by one file with each tab saved, so that work grew with the
square of the tab count. A quit now takes one writer from the store. Its first write sets the folder up and sweeps
it, and later writes only add a file. `testAQuitListsTheFolderOnceHoweverManyTabsItSaves` in `TerminalScrollbackTests`
saw 5 sweeps for 5 tabs before the fix, and sees 1 now.

Files changed: `TerminalApplet/ScrollbackStore.swift` and `TerminalApplet/TerminalApplet.swift`.

What is left: a quit still writes at most 1 MiB of text and 8 MiB of command marks for each shell tab, on the main
thread. It also walks each tab's whole primary screen for the marks, which Ghostty's 50 MB default bounds and 1 MiB
does not. With 29,042 commands the walk was about 30 ms of the 70 ms that a tab's save took. One measurement on this
machine, in a script and not in a test: 100 atomic writes of 1 MiB took 0.10 s.

The one decision left is whether ADR-08 allows that. Its Decision says "The main thread may do local work whose
duration uniterm bounds, such as a write of a known, small size."

- **It does, and the bug closes as by design.** Each write is bounded, and the quit already waits for the layout
  write. Only the user closes a bug this way.
- **It does not.** Then the writes move to a worker and the quit waits for them. The main thread still waits, since
  the app must not exit before the files exist. The read of each tab's text also stays on the main thread. So this
  changes no wait a user sees. The earlier options that drop scrollback past a time bound lose data to save about a
  millisecond for each tab.
