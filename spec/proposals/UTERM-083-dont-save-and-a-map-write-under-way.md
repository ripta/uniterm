# UTERM-083: Don't Save and a Map Write Under Way

**Status:** implemented
**Created:** 2026-12-16
**Updated:** 2026-12-22

## Dependencies

None.

## Impacts

- AppletKit's applet contract gains members for saves under way, and its save call takes the entries a question
  listed. Every applet but the map viewer takes the defaults for the new members.
- AtomicFile's file replacement gains a stop check and a backstop check between closing the staging file and the
  replace.
- UTERM-016 — "Save" and the map's unsaved state. This proposal changes what counts as unsaved while a write runs.
- UTERM-048 — the pane inspector shows the user a pane's unsaved work, and reads the same check. This proposal adds a
  field for saves under way to its Pane section.

## ADR Deviations

- ADR-05 P2: the host calls the applet's stop for saves under way when the user picks Close and Stop Saving or Quit
  and Stop Saving. No carve-out covers it. The host relays the user's explicit choice, and the applet stops its own
  writes. A stop that rode on the close or quit event would come too late at quit. See "The applet contract for saves
  under way".
- ADR-05 P4: a replace already under way when the user picks Close and Stop Saving keeps running after the pane closes.
  No carve-out covers it. It cannot be bounded, since uniterm cannot end a call parked in the kernel, as on a mount
  that does not answer. The late-outcome notice reports it when it lands. While it runs, the replace is not listed as a
  save under way, so no wait and no inspector field names it, and one that never returns is never reported. A write
  parked before its check is also left to return, and can then only remove its staging file.

## Summary

A map's close question can ask about pins that a running Save is already writing. Don't Save then does nothing, and
the pins land in the file the user just declined. This proposal settles which of the user's two answers wins. It also
settles what quit and the pane inspector say about a write under way, since they read the same check. Clear File Pins
and opening another file ask the same kind of question, and follow the close.

## Motivation

The bug is `spec/bugs/20261212-dont-save-does-not-stop-a-map-write-already-under-way.md`.

A map tab counts as unsaved until its write lands. `isDirty` compares the pins with what the map last saved, and the
saved copy changes only when the write succeeds. So while a Save writes, a close of the pane lists the tab as unsaved
work. The window asks Save, Don't Save, or Cancel. The tab never learns the answer. Don't Save closes the tab. The
write is not cancelled, and when it succeeds the file holds the pins.

The tab's own contract says a write under way goes on after a close. `shutDown`'s doc says a closed tab reports
nothing, "except that a write already under way still says when it fails." So the write's survival is intended. The
question that offers Don't Save is what misleads.

The same check has four readers:

- The pane close question and the window close question, in `MainWindowController`.
- The tab close question, in the map pane's own tab close.
- The quit question, in `WindowSet.shouldQuit`. Quit does not wait for a write under way. Today a quit during a save
  still asks, because the tab still counts as unsaved. Save there joins the running save and waits for it, with no way
  out on a mount that never answers. Don't Save quits, and the write may be cut off. The atomic replace keeps the old
  file whole.
- The pane inspector, which shows the user the pane's unsaved work.

A fix that only narrows the check changes all four. A quit during a save would then ask nothing, and could end the
app before the write lands.

## Design Decisions (Settled)

### Which answer wins at a close while a write runs

Original question: which of the user's two answers wins when a pane, tab, or window close asks about a map tab whose Save
is already under way. The candidates were: the earlier Save wins and the tab is left out of the question; Don't Save
wins and cancels a write that has not replaced the file; or the question stays and says the save is under way.

Decision: the close waits for the save, then asks. Waiting is the default, and stopping the save is a choice the user
makes by name.

- A close of a pane, a tab, or a window that holds a map tab with a save under way first waits for that save. The wait
  covers the whole save: its read-back, any question about a change on disk, and its write.
- While it waits, a sheet on the window says it is waiting for the save of the named file. It offers Cancel, which
  cancels the close and leaves the save running, and Close and Stop Saving. A save that ends within a fraction of a
  second shows no sheet. The sheet brings a hidden or minimized window forward. When the saves under way change, or
  what a stop would cost does, the sheet is shown again. Stop Saving reaches only the files the sheet named. It stops
  a save under way, and never starts one that has not begun, as after a Save answer. Either counts as stopped, with the
  same outcome for its edits.
- Once the save ends, the close goes on as today. It asks only about what is still unsaved: edits made after the save
  began, or the pins of a save that failed. A failed save leaves the pane open with its failure shown.
- Close and Stop Saving stops the write before it replaces the file, closes the pane, and keeps the pins in the closed
  record, so Reopen brings them back. The file stays as it was. A window close, and a close of the last pane, keep
  nothing to reopen, so their wait says the stopped file's edits are lost.
- A stop that comes too late, once the replace has begun, lets the write land. The late-outcome route then says the
  file was saved after all. A late success after a close is otherwise silent today, so this widens what the route
  reports for the map.
- A tab whose file holds exactly its pins shows as saved, not as unsaved and changed on disk. This holds at Reopen of
  a closed tab, and at any later change to the file.
- The save that the close question's own Save answer starts gets the same wait, with the same two choices. A Save on a
  mount that never answers then never leaves a pane that cannot close. Cancel at that wait leaves the save already
  running alone, and starts no save that has not begun.

Amended 2026-12-22; see Decision Log.

The wait runs as the close's async step on the main actor, as the close question does today. The main thread never
blocks on the write, which ADR-08 requires.

ADR-05 P4 asks that work an applet keeps alive after close be bounded and visible. Close and Stop Saving keeps no work
that can still change the file, except a replace already under way, and the late-outcome route reports that one. A
write parked in the kernel on a mount that does not answer holds a dispatch thread until the mount answers. That
thread can then only remove its staging file. uniterm cannot end a call parked in the kernel, so this reading treats
the thread as outside the applet's work.

Rationale: the user's earlier Save is honored by default, and its outcome is known before the pane goes. A failed save
leaves the pins in an open pane, where the quit question still sees them. Leaving the tab out of the question instead
would let a write fail after the close, with the pins only in the closed record, which quit does not ask about. A plain
wait would leave a pane that can never close on a dead mount, so the wait needs a way out. A way out that lets the
write go on would keep unbounded work alive after close, against ADR-05 P4. Stopping the write keeps the file as it
was, and the route reports the one case where the stop came too late. The question that only rewords Don't Save leaves
it unable to stop the save, and in a question listing several tabs it means two things at once. Cancelling on Don't
Save makes the file's state depend on timing, with no word to the user.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21


### What quit does while a write runs

Original question: what quit does while a map save is under way. The candidates were: quit waits for every write under
way, with a bound and an answer when it passes; quit asks as today, with Save waiting for the running write; or quit asks
nothing, and the layout keeps the pins for the next launch.

Decision: quit waits for every save under way, the way a close does, then asks.

- Before it asks about unsaved work, quit waits for each map save under way. The active window says the quit waits for
  the save of the named files. It offers Cancel, which cancels the quit and leaves the saves running, and Quit and Stop
  Saving.
- Quit and Stop Saving stops each write the wait named before its replace, starts no save the wait named that has not
  begun, and lets those tabs go. The quit then asks only about tabs that had no save stopped, so it never asks again
  about a file the user just chose to stop. Its text says the stopped files' edits are lost, since a quit keeps no
  Reopen record and the layout never holds pins.
- The stop returns at once and never waits on a write's thread. A write whose replace had begun when the stop came
  may land or may be cut off as the app ends. See Risks.
- The save that the quit question's own Save answer starts gets the same wait, with the same two choices. A Save on a
  mount that never answers then never holds the quit.
- After the saves end, the quit asks only about what is still unsaved, as today. A save the user joined that leaves
  later edits unsaved no longer stops the quit without a word.
- The wait is the quit's async step behind the deferred terminate reply that quit already uses. The main thread does
  not block, which ADR-08 requires. Quit and Stop Saving keeps one stuck write from holding the app, which ADR-07
  requires.

Amended 2026-12-22; see Decision Log.

Rationale: quit and close then read the same way, and the user's earlier Save is honored at both. Asking as today keeps
a quit that a dead mount can hold until a force quit, which loses the pins. Asking nothing loses the pins of a Save the
user asked for. Keeping pins in the layout reverses UTERM-016's decision that the layout never holds them. A single
question that lists saving files beside unsaved ones would give quit a different shape from the close.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### What the pane inspector shows while a write runs

Original question: what the pane inspector reports while a write runs. The candidates were: the same as the close
question; or unsaved work, as today, with a mark that a save is under way.

Decision: the inspector's Pane section gains a field of its own for saves under way. It shows the applet-contract member
that the close and the quit read to find them. "Unsaved work" stays as it is.

The question assumed the inspector reports to programs. It does not. The Pane Inspector is a panel for the user, with a
Copy control on each field, and scripts see only the fixed subset that `list-panes` carries, which never reads unsaved
work. So the choice is what the user sees in the panel.

Rationale: UTERM-048 puts the applet-contract fields first in the Pane section, and a close and a quit now act on this
member. A mark on each unsaved item would put the new state into the type every reader of unsaved work shares. Showing
nothing would hide the state that makes a close wait.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### The applet contract for saves under way

Added by the review's coherence pass: the close, quit, and inspector decisions read an applet-contract member that no
decision defined. The candidates were: a list and a wait, with the stop riding on the close and quit events; the same
list and wait plus a stop call; or a flag on each unsaved-work entry, with the existing save call reused to wait.

Decision: the applet contract gains three members for saves under way, each with a default that reports nothing or
does nothing.

- A list of saves under way, one labeled entry for each tab whose save is running, in tab order.
- An async wait that returns once every save under way has ended.
- A stop that the host calls when the user picks Close and Stop Saving or Quit and Stop Saving. It relays the user's
  choice, and the applet stops its own writes before their replace. It stops the saves of the tabs the host names, those
  the wait listed, and returns at once. It never waits on a write's thread, since a write parked on a mount that does not answer may never return. A
  write that checks the stop before its replace throws, and FileReplacement removes its staging file.
- A save the user stopped posts no "could not be saved" notice. A tab whose save was stopped stays unsaved and can be
  saved again, as when a quit is cancelled at a later question.
- The existing save call takes the unsaved-work entries the question listed, and saves only those. Save at a question
  then saves exactly what that question named, so a tab the user stopped and the quit let go is never saved again by
  that quit.
- The host gains the wait itself, and a way for a save to say it is asking the user. A tab close then shows the same
  wait as a pane close, and the wait never stacks a sheet on a question.
- Each unsaved-work entry counts its edits, so an edit made after a list was read is asked about again.

Amended 2026-12-22; see Decision Log.

ADR-05 P2 says the host never stops or signals the applet's work itself. The stop call departs from it, and the
departure is listed under ADR Deviations.

Rationale: the stop must happen when the user picks it. A stop that rides on the quit event would run only once the app
terminates, after the rest of the quit's questions, so a write the user stopped could still replace the file while the
quit's text said the edits were lost. A flag on each unsaved-work entry is the mark the inspector decision rejected,
and reusing the save call to wait would also save tabs the user has not been asked about.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Clear File Pins and opening another file while a save runs

Added by the review's coherence pass: Clear File Pins and opening another file in a map tab each ask the user to
discard unsaved edits. While the tab's Save is in its write phase, Discard does not stop the write. The write lands, and
the file holds the pins the user discarded. After Clear File Pins the tab no longer names that file, so nothing shows the
change. The candidates were: no addition, with the two questions filed as a bug; both questions follow the close
decision; or both questions stop the save when the user discards.

Decision: both discard questions follow the close decision. Each first waits for the save under way, with Cancel and
Stop Saving, then asks to discard only if edits remain unsaved. Cancel at the discard question that follows a stop
leaves the tab unsaved and saveable.

As a backstop, a map write checks just before its replace that the tab still names the path the save started from and
still shows the same opened file. A write that fails the check does not replace the file, and the map warns that the
file was not saved, since it now shows another file or read it again. This keeps the read-back
phase's rule, that a discard means the user gave the edits up, for any path that changes the tab's file without the
wait.

Amended 2026-12-22; see Decision Log.

Rationale: the code's own comment says these questions mean the user gave the edits up and Save writes nothing. The code
keeps that only until the write starts, so the failure is current. Stopping the save on Discard would make the result
depend on timing, which the close decision rejected. It would also drop edits the user had just saved, with no Reopen
record, since the tab moves to another file.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

## Design Decisions (Open)

None.

## Risks

- **A quit during a save ends the write early, and the user believes the file is saved** — likelihood: low, impact:
  medium. Mitigation: quit waits for every save under way before it asks. Only Quit and Stop Saving ends a save, and
  its text says the stopped files' edits are lost.
- **A wait at a close or a quit hangs on a mount that never answers** — likelihood: low, impact: high. Mitigation: every
  wait, including the one for a save the question's own Save answer starts, offers Cancel and Stop Saving. The stop
  returns at once and never waits on a write's thread, so no stuck write holds a pane, a window, or the app.
- **Quit and Stop Saving ends the app while a replace is under way** — likelihood: low, impact: medium. On a volume
  whose replace is not one atomic step, such as some network shares, the app may end with the old file moved aside or
  the new one half in place. Accepted: it needs a slow mount, a stop that lands inside the replace, and a quit, all at
  once. Today's Don't Save at quit has the same exposure. A bounded wait for a replace already under way, with a final
  choice to quit anyway, would mitigate it. The user kept the way out without that wait at the review gate on
  2026-12-21.
- **A staging file stays beside the user's file** — likelihood: low, impact: low. A write parked in its fill when the app
  ends never runs the step that removes its hidden `.uniterm-` staging file. Accepted: the file is hidden, holds no
  more than the user's own pins, and today's Don't Save at quit leaves the same file. (autonomous)
- **Pins kept only for Reopen are lost at quit** — likelihood: low, impact: medium. After Close and Stop Saving, the
  pins live in the closed record for the rest of the launch, and quit does not ask about closed records. Mitigation:
  the wait's text says the edits stay only for Reopen until uniterm quits. (autonomous)
- **The stop call widens ADR-05 P2's exception** — likelihood: low, impact: low. Another applet could copy the stop for
  work that is not the user's explicit choice. Mitigation: the deviation is listed, and the contract's doc limits the
  stop to the user's Stop Saving choice. (autonomous)

No one-way door: every change is in the one app binary. No layout, stored, or wire format changes.

## Milestones

### M1: A close answer is honored for a map write under way

**Status:** DONE

- A save held in each phase, the read-back, the question about a change on disk, and the write, makes a pane close, a
  tab close, a window close, and a quit wait. Cancel leaves the save running, and the save then completes
- Close and Stop Saving leaves the file as it was. After a pane or tab close that keeps a closed record, Reopen brings
  back the pins as unsaved. Amended 2026-12-22; see Decision Log.
- A stop that arrives once the replace has begun lets the write land, and the late-outcome route says the file was
  saved
- Reopen of a closed tab, and undo of a pane close, whose file holds exactly its unsaved pins shows the tab as saved,
  with no change-on-disk warning, and its next Save asks no conflict question
- A stop raced against the replace, with the write held between closing the staging file and the replace, ends in
  either the stop or a reported landing, never a stop reported while the file changed
- A window close with saves under way in several panes shows one wait that names every file being saved
- Save answered at a close or a quit, on a write held open, shows the same wait with the same two choices
- Quit and Stop Saving does not ask again about a stopped tab, and its text says the stopped files' edits are lost
- The stop returns at once with a write held open, and a stopped save posts no failure notice. A quit cancelled after a
  stop leaves the stopped tab unsaved and saveable
- Clear File Pins and opening another file, on a held save, wait with the same choices, then ask to discard only if
  edits remain. Cancel at that question leaves the tab unsaved and saveable
- A write whose tab moved to another file, or to none, before its replace does not replace the file
- A stopped save ends at once for its tab: the tab leaves the list of saves under way and the inspector field, a new
  Save runs instead of joining the parked one, and a later close does not wait on it
- Clear File Pins, opening another file, and the pane's own tab close stop only the saves of the tabs they act on.
  Another tab's save in the same pane still finishes
- Save at a quit after Quit and Stop Saving saves only the tabs the question listed, and starts no write for a stopped
  tab
- The backstop reads state that is safe off the main thread, which the main actor moves whenever the tab's file
  changes, Revert included
- A stop during a Save that loops over several panes leaves no pane both unsaved and unnamed
- A Save that writes every listed entry lets the close or quit go on, even while a stopped tab stays unsaved. The save
  call's doc says it saves the listed entries
- A tab edited in another window, or by a driver, while a question is up, and not on that question's list, is asked
  about after the Save answer. It is never dropped without a word
- The host hands each applet only its own listed entries, and the contract's default and the test applets take the new
  parameter
- An edit made after Save began is asked about once the save ends, and Save then writes it. Neither a close nor a quit
  stops without a word
- The wait's text for Close and Stop Saving says the edits stay only for Reopen until uniterm quits. At a window close,
  or a close of the last pane, it says the edits are lost. Amended 2026-12-22; see Decision Log.
- The wait shows no second sheet on a window that is already asking. Stopping ends a conflict question or a save panel
  that the save is waiting on
- The pane inspector's field for saves under way names a file as soon as its save starts, and shows none after it ends

**As built:**

- The bug in `spec/bugs/20261212-dont-save-does-not-stop-a-map-write-already-under-way.md` is fixed. On the old code,
  `testDontSaveAtACloseLeavesAFileWhoseWriteIsUnderWay` held a write open, answered Don't Save, and failed with
  `("234 bytes") is not equal to ("138 bytes") - the declined pins reached the file`. The new close asks nothing while
  a save runs, so `testStopAtATabCloseLeavesTheFileAndReopenBringsThePinsBack` replaced it.
- The wait sheet shows only after 300 ms, so an ordinary save closes without a flash.
- A window close and a close of the last pane keep nothing to reopen, so their wait says the edits are lost. See
  Decision Log.
- Cancel at the wait for a Save answer leaves the save already running alone and starts no other. See Decision Log.
- Stop Saving reaches only the files the sheet named. A save that started while the sheet was up brings the sheet back
  with its name. After a Save answer each listed entry is saved on its own, so a named entry whose save has not begun
  is never started, and counts as stopped.
- The host each applet holds forwards the wait, a save's own questions, and the question about unsaved work to its
  window. These three host members have no default, so a forwarding host that drops one does not compile. Before, a map
  tab close waited in silence, Clear File Pins did too, and no wait stepped down for a save's question.
- The same gap left a map tab close with unsaved pins doing nothing, since map tabs were added. Package tests through a
  map pane's own host, and `MapViewerUITests`, now cover it.
- The wait's sheet tells the user's button from its own end, so a Cancel that the end of the save overtakes still
  cancels the close.
- `MapViewerUITests` drives a held write in the app: a quit, a tab close, and Clear File Pins each show the wait, and
  stopping leaves the file as it was. Opening another file has no test through a real pane's host.
- A pane that becomes the last one during its wait is shown the wait again, with the lost-edits text, before a stop
  counts.
- Residual: a Save As whose write passed its last check before the tab moved to another file writes the new file, and
  the tab keeps naming what it moved to.

## Decision Log

- 2026-12-16: Drafted from the bug, which a triage run confirmed by trace. The user chose a proposal over a fix now,
  since the close, quit, and inspector decisions are linked.
- 2026-12-21: Review start: 1 milestone, 0 settled decisions, 2 risks, no Live after lines or row gates, no
  out-of-scope statements; the user asked for an autonomous review of the three open questions. Proposal at the
  commit "Draft a proposal for Don't Save meeting a map write under way".
- 2026-12-21: A close waits for a map save under way, then asks about what is still unsaved. The wait offers Cancel
  and Close and Stop Saving, which stops the write before its replace. A stop that came too late is reported, and
  Reopen shows a tab whose file holds its pins as saved. Converged in 2 passes. The late-landing report widens what
  the late-outcome route reports for the map. The Reopen fix covers a bug the same path shows today.
  (autonomous, addition)
- 2026-12-21: Quit waits for every map save under way, then asks. The wait offers Cancel and Quit and Stop Saving.
  A stopped tab is let go, the question names the edits as lost, and the quit's own Save gets the same wait.
  Converged in 1 pass. (autonomous)
- 2026-12-21: The pane inspector gains a Pane field for saves under way, showing the contract member the close and
  quit read. The question assumed the inspector reports to programs. It shows only the user, and `list-panes` never
  reads unsaved work. Converged in 1 pass. (autonomous)
- 2026-12-21: Amended the close decision. The save that the close question's own Save answer starts gets the same wait
  and choices. Before, the decision covered only a save already under way, so a Save answered on a dead mount still
  left a pane that could not close. (autonomous)
- 2026-12-21: The applet contract gains a list of saves under way, a wait, and a stop the host calls on the user's
  Stop Saving. The stop returns at once, and is listed as a deviation from ADR-05 P2. A stop riding on the quit event
  would come after the quit's other questions. Converged in 1 pass. (autonomous)
- 2026-12-21: Clear File Pins and opening another file wait for a save under way the way a close does, and a write
  checks before its replace that its tab still names its file. Converged in 1 pass. (autonomous, addition)
- 2026-12-21: Amended the quit decision. A replace that had begun when Quit and Stop Saving came is no longer waited
  for, since a replace parked on a dead mount would hold the quit. Before, it said such a write "is let finish before
  the app ends". (autonomous)
- 2026-12-21: Amended the contract decision. The save call takes the entries the question listed, and saves only
  those. Before, it saved every unsaved tab, so a quit's Save after Quit and Stop Saving started a new write for the
  stopped tab on the same dead mount. (autonomous)
- 2026-12-21: Coherence review converged in 3 passes: a full pass, a re-check that found a stopped tab saved again by
  the quit's Save, and a closing re-check of that fix. M1 now holds 23 checks. (autonomous)
- 2026-12-21: Risks rewritten for the settled design. Added: a replace under way when Quit and Stop Saving ends the
  app (accepted, low likelihood, with its mitigation held for the review gate); a staging file left behind (accepted);
  pins kept only for Reopen lost at quit (mitigated by the wait's text); the stop call widening ADR-05 P2's exception
  (mitigated by the listed deviation). (autonomous)
- 2026-12-21: Corrected the Motivation and Impacts. Save at quit joins the running save rather than starting a second
  one. The pane's own tab close is a fourth reader of the check. The inspector shows the user the pane's unsaved work,
  not programs. (autonomous)
- 2026-12-21: Review gate: kept all. The user kept the way out of the wait, Stop Saving, with its cases: the stop check
  before the replace, the late-stop report, the stop call, and quit letting stopped tabs go. The user declined the
  bounded quit-time wait for a replace under way, and accepted the half-replace risk. The user kept the two additions:
  Clear File Pins and opening another file follow the close, and a late stop is reported with Reopen showing a saved
  tab as saved. The user kept the ADR-05 P2 departure as a deviation, not an amendment.
- 2026-12-21: No decision earns an ADR. The one cross-applet candidate, that a close never abandons a save the user asked
  for without the user's choice, does not hold for the browser's Save Tabs As, whose write still finishes after its pane
  closes.
- 2026-12-21: Accepted by the user after the review.
- 2026-12-21: Scheduled as UTERM-083 M1 in queue.md.
- 2026-12-22: Amended the close decision and two M1 checks, as a run best guess in M1. The decision said Close and Stop
  Saving "keeps the pins in the closed record, so Reopen brings them back", and the last check but two said the wait's
  text "says the edits stay only for Reopen until uniterm quits". A window close, and a close of the last pane, clear
  the closed records, so that text would be false there. Their wait says the edits are lost. The decision also said
  "the pane says it is waiting". The wait is a sheet on the window, and it holds back for a save that ends at once.
  (autonomous)
- 2026-12-22: Amended the contract decision, as a run best guess in M1. It named three members only. A tab close runs
  inside the applet, so the host also offers it the wait, and a save tells the host when it is asking. Entries count
  their edits, since a list of tabs alone cannot show an edit made after it was read. (autonomous)
- 2026-12-22: Amended the second M1 check, as a run best guess in M1. It said "Close and Stop Saving leaves the file as
  it was, and Reopen brings back the pins as unsaved". A window close and a last-pane close keep nothing to reopen, so
  Reopen holds only after a pane or tab close that keeps a closed record. (autonomous)
- 2026-12-22: Amended the contract and quit decisions, as a run best guess after review. The contract said the stop
  "stops every save the applet has", and the quit decision said "stops each write before its replace". A save started
  while the sheet was up was then stopped and let go without its name ever being shown. The stop now reaches the tabs
  the sheet named, and a sheet whose saves or cost changed is shown again. The quit decision's marker replaces its
  2026-12-21 one. (autonomous)
- 2026-12-22: Cancel at the wait for a Save answer starts no save that has not begun, as a run best guess after review.
  The running save goes on, as the decision says. An untitled entry would otherwise open a save panel after the user
  cancelled the close. (autonomous)
- 2026-12-22: A write refused because its tab left its file, or read it again, warns that the file was not saved, as a
  run best guess in M1. No decision covered what the user hears. A silent refusal would let them believe the Save
  landed. (autonomous)
- 2026-12-22: A file that holds exactly a tab's pins counts as saved at any change on disk, not only at Reopen and after
  a late landing, as a run best guess in M1. The close decision said "Reopen of a closed tab whose file now holds
  exactly its unsaved pins shows the tab as saved". One rule reads the file the same way whenever it is read.
  (autonomous)
- 2026-12-22: The wait's sheet brings a hidden or minimized window forward, as a run best guess in M1. A sheet the user
  cannot see would hold a close or a quit with no sign why. (autonomous)
- 2026-12-22: Listed ADR-05 P4 under ADR Deviations, as a run best guess after review. The close decision already
  stated the reading in its prose. No code changed. (autonomous)
- 2026-12-22: Amended the close and quit decisions, as a run best guess after the row review. The close decision said
  "Stop Saving stops only the saves the sheet named", and the quit decision said "stops each write the wait named".
  After a Save answer the wait also names files whose save has not begun, and those were written after Stop Saving.
  Stop Saving now starts none of them and treats each as stopped. (autonomous)
- 2026-12-22: Widened the ADR-05 P4 entry under ADR Deviations, as a run best guess after the row review. It did not
  say that the replace is not listed as a save under way, that one which never returns is never reported, or that a
  write parked before its check is also left to return. No code changed for it. (autonomous)
- 2026-12-22: Correction of fact. Impacts said its save call takes the entries a question "listed. Every applet takes
  the defaults for the new members." The map viewer overrides them, since it is the applet whose saves the members
  report. Every other applet takes the defaults.
- 2026-12-22: Correction of fact. The entry above that begins "A write refused because its tab left its file" amended
  the decision "Clear File Pins and opening another file while a save runs" and did not name it or quote it. Before,
  that decision said "A write that fails the check does not replace the file." It now adds that the map warns the file
  was not saved.

## References

- `spec/bugs/20261212-dont-save-does-not-stop-a-map-write-already-under-way.md`
- `spec/bugs/20261212-a-tab-save-that-ends-after-its-window-closed-says-nothing.md`: how a late write's outcome reaches
  the user once its window has closed
- [A program that keeps editing a map holds a close or a quit at its unsaved
  question](../bugs/20261222-a-program-that-keeps-editing-a-map-holds-a-close-or-a-quit-at-its-question.md): an edit a
  program makes while an unsaved question is up brings the question back, with no bound
