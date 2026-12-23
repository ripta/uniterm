# UTERM-087 M1 and M2: The File Explorer's Probes and Its Empty Applet

<!-- session-report owner: b268048b-4149-41b9-bc6f-bd6efcd1dc84 -->

Work-queue run started 2026-12-23, one row. This report carries the run state. UTERM-087 adds an applet that lists a
folder. M1 checks the facts its design rests on, in throwaway virtual machines. M2 adds the empty applet.

## Status

| Milestone | Run status |
|---|---|
| UTERM-087 M1 | DONE |
| UTERM-087 M2 | DONE |

The run is finished. Both milestones are built and reviewed, and the row has moved to `history.md`. UTERM-087 stays
accepted, since M3 to M16 remain.

The row has no dependency. No row is held or blocked. The run is serial, with no row branch or worktree. The run and the
row start from the snip marker that follows "Wrap five long lines in the command results report". The specs live in
this repo, so the code commits are the specs commits.

`make ci-waiting-evidence` ran once at the start. Nothing it watches had fired. The pull request runs toward the next
first-try measurement stood at 16 of 50.

## Best guesses from the plan

1. File Explorer goes last in the launcher and gets no Cmd-digit. Nine entries already use Cmd-1 to Cmd-9.
2. A new pane whose source folder is gone starts in the home folder, as a terminal does.
3. A restored pane whose folder is gone keeps that folder and says it cannot be found. Its saved folder is not
   overwritten. The full set of ways out comes in M4.
4. While the folder is being checked, `currentDirectory` gives the requested path, as the terminal does.
5. The pane keeps a link's own path for its title and saved folder. Only the read-scope check uses the real path.
6. M2 keeps every tab of a saved description that holds several, and writes them all back. M5 then needs no version
   change.
7. The type does not claim `public.folder` until M7, since the catalog audit refuses a second alternate.
8. A program's capture of the pane gets `unsupported-content` until M15.
9. A window title that shows a folder outside a program's read scope is a bug every applet shares, if it is one. It is
   filed, not fixed for the explorer alone.
10. README, glossary, and scripting docs wait for M15.

## Check scope

The project has no suite map. M1 changes no code, so it runs `proposals.py check` and `freeze`. M2 runs the full package
suite, and the project's "Test Scope" rule picks its UI classes. This Mac has no Xcode, so builds and tests run in the
`uniterm-ui` VM.

## Awaiting the user's ruling

M1 left three pending overrides in the proposal. Each sits beside a decision the user made, and that decision's text is
unchanged. None holds M2.

M2 also added an ADR-05 P4 deviation to the proposal as a best guess, for the user to rule on. See "M2: the applet
shell".

1. **The 1984 date.** On macOS 26.6.2 the date greys a folder or an empty file, and not a file that holds data. The
   recommendation is to give a staging file Finder's type `brok` and creator `MACS` as well, as Finder's own file copy
   does. Kept as written, a file being copied looks finished in Finder, and so does a file a crash leaves behind.
2. **FAT32.** The rule refuses a volume that cannot make a name only when it is free, and reads that from the volume's
   capability. On FAT32 the capability is clear and the call worked. The recommendation is to follow the capability, so
   FAT32 is refused, because nothing measured whether the call is atomic there.
3. **The file-events filter.** The decision filters events to the folder's direct children. An SMB share reports another
   Mac's add, remove, or rename only as an event on the folder itself. The recommendation is to keep that event and list
   the folder again. Kept as written, such a change shows only when the pane next gains focus.

## M1: probes

### What landed

One commit, "Record what the file explorer's probes found". It changes only the proposal: M1's As built block, three
pending overrides, corrected facts in two risks, and new checks on M3, M4, and M10. No product code changed.

### How the probes ran

- Two clones of the `uniterm-ui` VM, `uniterm-probe-a` and `uniterm-probe-b`, on macOS 26.6.2. Both are deleted.
  `uniterm-ui` itself was not started or changed.
- APFS, ExFAT, and FAT32 disk images on this Mac, on macOS 27.0, attached hidden from Finder. All are detached and
  deleted.
- The probe source, raw logs, and screenshots are in the session's scratchpad, in no commit. A reboot can clear them.
  The As built block carries the method and each reading.

### Readings

| Probe | Reading |
|---|---|
| Desktop, Documents, Downloads | Each prompts, and the listing call blocks behind the prompt. Don't Allow gives `EPERM`, with no second prompt. `stat` still succeeds. A network volume prompts too |
| File events | Local APFS, ExFAT, and FAT32 report each change with the entry's path. On an SMB share, the serving Mac's changes arrive as a folder event with no name, or not at all |
| Exclusive rename | APFS has it. ExFAT and a Mac's SMB share do not. FAT32 reports none, though the call worked |
| Free space on a share | The client sees the server's figure. `write` accepted 2 GiB onto a full share, and only `fsync` and `close` failed |
| Finder progress | Finder draws a published `Progress` whose kind is file and that carries the entry's URL |
| The 1984 date | It reads back everywhere. Finder matches exactly 08:00:00 UTC. It greys folders and empty files only |

### Limits

- The permission, share, and Finder readings are from macOS 26.6.2 in a VM. They were not repeated on macOS 27.
- The share was one Mac VM serving another over SMB. The clones could not reach each other, so this Mac relayed the
  connection. No NAS, Windows server, NFS, or AFP share was probed.
- Folders that need Full Disk Access were not probed. Nor was whether a grant in System Settings takes effect without a
  relaunch.
- Whether `renamex_np` with `RENAME_EXCL` is atomic on FAT32 was not measured.

### Deviations from the plan

- Clone A booted with System Integrity Protection off, where nothing prompts. The implementer turned it on through
  recovery, inside the clone.
- A permission prompt for the VM's guest agent blocked share access in clone A. The implementer ended the guest's
  `UserNotificationCenter` to dismiss it, and did not approve it.
- A request from the landing session for one VM slot came mid-run. The probes that needed both clones ran first, and
  clone B was deleted before the rest.

### Checks

| Check | Result |
|---|---|
| `proposals.py check` | Three new findings, one for each pending override on UTERM-087. They clear when the user answers. The five older findings are unchanged |
| `proposals.py freeze` | No hunk on UTERM-087 |

Scope: the plan's. No test suite ran, because no code changed. Nothing widened.

### Review findings

| Finding | Disposition |
|---|---|
| The wording of three of the user's decisions was edited | Fixed. The texts match the base again, and the readings sit in As built |
| FAT32's reading settles a conflict inside the user's rule | Left for the user, as a pending override |
| A share's folder-level event contradicts the filter the user chose | Left for the user, as a pending override |
| The permission risk named M3, which had no check for a refusal | Fixed. M3 and M4 each gained a check |
| The refused-folder advice pointed every refusal at one settings pane | Fixed. It covers the four probed cases only |
| One sentence on listings did not match its log | Fixed |
| M10 had no check for a failure at `fsync` or `close` | Fixed, with a new check |
| M10 ran one order of restoring dates | Fixed, with a new check |

The ADR check found no conflict, no new deviation, and no decision that earns an ADR. It noted for M3 that a listing
blocked behind a permission prompt can outlive its pane. The listed ADR-05 P4 deviation is worded for a copy or move, so
M3 should confirm that reading or widen the wording.

### Best guesses

- The new checks on M3, M4, and M10 are the run's, marked so in the Decision Log.
- A refused folder's message names Privacy & Security, Files and Folders. M1 did not open that pane.

### Edits the run found and did not make

`proposals.py freeze` reports hunks of origin `other` on UTERM-003, 017, 042, 058, 071, 072, and 075. Other sessions
made them. The run left them alone.

### Bugs found

None.

## M2: the applet shell

### What landed

Two commits. "File the folder a terminal beside a withheld pane tells a program" holds the bug file. "Add the File
Explorer applet as an empty pane with a folder" holds the milestone.

- A new `FileExplorerApplet` module. The pane opens from the launcher, from `open-pane`, and from a layout request. It
  holds a folder, lists nothing yet, and comes back after a relaunch.
- The terminal's waiting view is now a shared view in AppletKit that takes its words and identifiers from its caller.
  The terminal's own are unchanged, and a test pins them.
- The pane tells a program its title and directory only when the folder's real path is known and inside the program's
  read scope.
- The explorer checks its folder through a directory resolver of its own, so folders parked on dead mounts there delay
  no terminal's check. `scripts/check-resolved-directory.sh` now allows the app's two resolvers and nothing more.

### Checks

All ran on the final files. Builds and tests ran in the `uniterm-ui` VM.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check`, `test-ci` | Pass |
| `make test-package` | 8,077 tests, 45 skipped, 0 failures, 1,117 s of test time. The log store pass ran 4 tests, 0 failures |
| `FileExplorerUITests`, `LauncherUITests`, `ScriptRunUITests`, `DirectoryWaitUITests` | 17 tests, 0 failures |
| `LayoutUITests` | 16 tests, 0 failures |
| `proposals.py check` | The three pending overrides, and the row waiting to move to `history.md` |

- **Scope:** the plan's list, for the reasons it gave.
- **Widened:** `make test-ci` joined because a file under `scripts/` changed. The reach check found a reach into access
  boundaries, persisted data, and the kinds `open-pane` accepts. The full package suite had already run. The project's
  "Test Scope" rule keeps the full UI suite out, so the run added `LayoutUITests`, which restores panes through the
  changed app delegate.
- **Outside the plan's paths:** `CJanet/uniterm_janet.c` for the `open-pane` docstring, `DirectoryResolver.swift` for a
  doc comment, `Makefile` for one help line, `scripts/check-resolved-directory.sh`, and the bug file with its index row.
- **UI runs:** three ran on the final files. None opened a session outside the build, and none left a crash report.
- **Crash reports:** the package run named three helper reports, each a deliberate abort from the tests' fault
  injection. Two carry times from before the run, and why they were listed again was not found.
- **An early failure:** the first UI run failed one new test, which assumed the new terminal's pane number. It now
  finds the focused pane.
- **Test cost:** the explorer's package classes each run in under 1 s. The explorer's UI test takes 7.6 s. One new
  package test waits 0.5 s to show that a path beyond the resolver's bound has not started.
- **Not checked:** nobody looked at the pane on screen. Light and dark, narrow widths, and VoiceOver are unchecked.

### Review findings

| Finding | Disposition |
|---|---|
| A click into the pane did not check the folder's real path again | Confirmed by a failing test, and fixed |
| The test of the real-path resolver's bound passed with the bound removed | Fixed. It failed with the bound removed |
| `list-panes` had no test with the real path pending or failed | Fixed, with a test |
| A doc comment named the waiting view's callers | Fixed |
| Nothing tested that the keyboard follows the waiting view | Fixed, with a test |
| The folder check shared the app's resolver, against the proposal's "queues of the explorer's own" | Confirmed, and fixed with the explorer's own resolver |
| A folder check parked on a dead mount outlives a closed pane, which ADR-05 P4's listed deviation does not cover | A new deviation in the proposal, as a best guess for the user |
| A terminal opened beside a withheld pane tells a program the folder | Filed as a bug. See below |

The ADR check found no confirmed conflict, and no decision that earns an ADR. Its note for M3 and M15: the real path is
checked again only when a folder is shown or focused, so a listing or a capture should resolve it at the time of use.

### Best guesses

- The plan's ten, with these changes from the planning pass:
  - The shared waiting view takes its words as parameters. Moving it as it was would give the explorer the terminal's.
  - M2 publishes the selected tab only, and writes the other saved tabs back untouched.
  - The window title is always "uniterm", so `list-windows` tells a program nothing about the folder. Guess 9 is moot.
  - The `open-pane` docstring in the Janet binding names the new kind now. The three docs still wait for M15.
- A folder with no last component, such as `/`, takes its path as its title.
- A restored pane whose folder is gone shows a message and no button. M4 owns the ways out.
- The explorer has its own directory resolver. UTERM-050's text says the app builds one. That proposal is implemented
  and was left as it is, and UTERM-087's Decision Log records the change.
- The new ADR-05 P4 deviation is the run's. If the user rejects it, the explorer needs a way to bound or show a parked
  folder check, which uniterm cannot end.

### Bugs found

- **Filed:** `spec/bugs/20261223-a-terminal-opened-beside-a-withheld-pane-tells-a-program-its-folder.md`. A program that
  controls a pane whose folder is outside its read scope can open a terminal beside it. The terminal starts in that
  folder and reports it. A test confirmed it for the explorer. The same path through a viewer was traced, not run. The
  fix needs a design call, and the file lays out four options.

## Row review and final review

The run has one row, so the row review and the final review cover the same three commits. One review served as both,
with the ADR review included. The range adds and edits no ADR.

### What landed

Two commits. "File two directory-check bugs, and note ADRs on the folder bug's options" holds the bug files. "Withdraw
a closed explorer pane's waiting folder checks" holds the fixes.

### Review findings

| Finding | Disposition |
|---|---|
| UTERM-050 says the app builds one directory resolver, and M2 shipped two | Fixed. UTERM-087's Impacts lists UTERM-050, which carries a "Superseded in part" marker |
| A folder check or real-path resolve still waiting in a queue started after its pane closed | Confirmed by failing tests, and fixed. A request is withdrawn when its pane closes or Home is pressed |
| The new ADR-05 P4 bullet promised that a parked call returns | Fixed. It may return after the close, or never |
| The USB-stick risk read as if the user accepted the refusal for a Mac's SMB share | Fixed. The acceptance covers ExFAT, as recorded |
| The resolver guard's new scan failed on some valid code and passed some it should fail | Fixed, with nine self-test cases. Its header names what a text scan cannot catch |
| A doc comment lost its paragraph break | Fixed |
| M10 carried two "Amended" markers | Fixed |
| Two of the folder bug's options meet ADR-15 and ADR-06 | Fixed. The bug file says so |
| The folder bug's Cause gives no line numbers | Dismissed. This project names the calls a bug file points at, not their lines |

### Checks

All ran on the final files. Builds and tests ran in the `uniterm-ui` VM.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check`, `test-ci` | Pass |
| `make test-package` | 8,083 tests, 45 skipped, 0 failures. The log store pass ran 4 tests, 0 failures |
| `FileExplorerUITests`, `DirectoryWaitUITests`, `LauncherUITests`, `TerminalUITests` | 23 tests, 0 failures |
| `proposals.py check` and `freeze` | Nothing new. No hunk on UTERM-050 or UTERM-087 |

- **Scope:** derived from the fixes' own files. The shared resolver changed, so the full package suite ran, and
  `TerminalUITests` joined the explorer, directory wait, and launcher classes.
- **Reach check:** it found a reach into the read-scope boundary, the saved folder, and directory validation. The
  package suite and the UI classes above already cover each, so nothing was added.
- **UI run:** it opened no session outside the build and left no crash report.
- **Crash reports:** the package run named four helper reports, each a deliberate abort from the tests' fault injection.
- **Test cost:** four new tests each wait 0.5 s to show that a withdrawn request never starts.

### Best guesses

- The shared resolver gained one method that honors cancellation, and only the explorer calls it. Making the existing
  check honor cancellation would change the open panel's behavior, which already cancels its check task.

### Bugs found

- **Filed:** `spec/bugs/20261223-a-closed-terminal-tabs-waiting-directory-check-still-starts.md`. The terminal has the
  gap the explorer just closed. Traced, not run.
- **Filed:** `spec/bugs/20261223-two-waiters-queued-on-one-path-can-check-it-twice.md`. Seen in a test of the shared
  resolver. The two checks never run at once.
- **Not a bug:** a compiler warning in `UnsavedHandoffTests.swift` about a value changed after a closure captured it.
  The closure and the test both run on the main actor, and each write comes before the call that reads it.

## For the next row

The reviews named these for M3 to M6. None is a defect today.

- **The real path can go stale.** It is checked when a folder is shown and when the keyboard enters the pane. A listing
  or a capture should resolve it at the time of use, so a link changed in between cannot list one folder while the read
  scope is judged on another.
- **Returning to the window refreshes nothing.** `windowDidBecomeKey` does not call the applet's `focus()`. M6's look on
  focus needs that path.
- **The Home button acts only while the folder is being checked.** A waiting view reused for a blocked listing needs
  that guard widened.
- **The folder check says only found or not.** A refusal by macOS shows in the listing's error, as M1 read.
- **Some state is per pane and must become per tab.** That covers the rule that a restored folder stays when it is
  gone, the generation counter, and the real paths of tabs that are not selected, which M5's `list-panes` check needs.
- **A listing blocked behind a permission prompt can outlive its pane.** The run's ADR-05 P4 deviation covers a folder
  check and a real-path resolve. M3 should confirm it covers the listing, or withdraw the listing too.

## Left for the user

- The three pending overrides at the top of this report.
- The run's ADR-05 P4 deviation: a folder check or real-path resolve already in the kernel when its pane closes may
  return after the close, or never. The user accepted the earlier P4 deviation for copies and moves only.
- Under the rule as written, the explorer puts nothing under a new name on a Mac's SMB share.
- The pane has not been looked at on screen: light and dark, narrow widths, and VoiceOver.
- The folder prompts and Finder's drawing were read on macOS 26.6.2 in a VM, not on macOS 27.
- Hunks of origin `other` that `proposals.py freeze` reports on UTERM-003, 017, 042, 058, 071, 072, and 075. The run
  did not make them and left them alone.
