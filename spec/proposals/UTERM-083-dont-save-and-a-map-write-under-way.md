# UTERM-083: Don't Save and a Map Write Under Way

**Status:** draft
**Created:** 2026-12-16
**Updated:** 2026-12-16

## Dependencies

None.

## Impacts

- UTERM-016 — "Save" and the map's unsaved state. This proposal changes what counts as unsaved while a write runs.
- UTERM-048 — the pane inspector reports a pane's unsaved work to programs. That report reads the same check.

## ADR Deviations

None.

## Summary

A map's close question can ask about pins that a running Save is already writing. Don't Save then does nothing, and
the pins land in the file the user just declined. This proposal settles which of the user's two answers wins. It also
settles what quit and the pane inspector say about a write under way, since they read the same check.

## Motivation

The bug is `spec/bugs/20261212-dont-save-does-not-stop-a-map-write-already-under-way.md`.

A map tab counts as unsaved until its write lands. `isDirty` compares the pins with what the map last saved, and the
saved copy changes only when the write succeeds. So while a Save writes, a close of the pane lists the tab as unsaved
work. The window asks Save, Don't Save, or Cancel. The tab never learns the answer. Don't Save closes the tab. The
write is not cancelled, and when it succeeds the file holds the pins.

The tab's own contract says a write under way goes on after a close. `shutDown`'s doc says a closed tab reports
nothing, "except that a write already under way still says when it fails." So the write's survival is intended. The
question that offers Don't Save is what misleads.

The same check has three readers:

- The pane close question and the window close question, in `MainWindowController`.
- The quit question, in `WindowSet.shouldQuit`. Quit does not wait for a write under way. Today a quit during a save
  still asks, because the tab still counts as unsaved. Save there runs a second save. Don't Save quits, and the write
  may be cut off. The atomic replace keeps the old file whole.
- The pane inspector, which tells a program the pane's unsaved work.

A fix that only narrows the check changes all three. A quit during a save would then ask nothing, and could end the
app before the write lands.

## Design Decisions (Settled)

None yet.

## Design Decisions (Open)

### Which answer wins at a close while a write runs

- The earlier Save wins. A tab whose running write already holds its current pins is left out of the close question.
  An edit made after the save began still makes the tab unsaved, and the question lists it. Don't Save then discards
  only those later edits. The write lands, or its failure is reported, as today. Reopen brings back the pane as it was
  closed, with its pins.
- Don't Save wins. The close cancels a write that has not replaced the file yet. A write past that point still lands.
  This needs the file writer to accept a cancel before its replace. Whether it can do that without leaving a staging
  file is not checked.
- The question stays, and says the save is under way. Its text names the file being written and says Don't Save keeps
  that save. It keeps one check for every reader. It still offers a choice the user may read as stopping the save.

### What quit does while a write runs

- Quit waits for every write under way, then quits. A write on a mount that never answers would hold the quit, so the
  wait needs a bound and an answer for the user when it passes it.
- Quit asks as today, because a quit counts a running write as unsaved work, apart from the close's check. Save at quit
  then waits for the running write instead of starting a second one.
- Quit asks nothing about a running write, and the layout keeps the pins as unsaved work for the next launch. A write
  cut off at quit leaves the old file whole.

### What the pane inspector reports while a write runs

- The same as the close question, whatever it is decided to be.
- Unsaved work, as today, with a mark that a save is under way.

## Risks

- **A quit during a save ends the write early, and the user believes the file is saved** — likelihood: low, impact:
  medium. Mitigation: the quit decision above. Each candidate names what quit does with the write.
- **A wait at quit hangs on a dead mount** — likelihood: low, impact: high. Mitigation: any waiting candidate carries a
  bound and tells the user when it passes.

## Milestones

### M1: A close answer is honored for a map write under way

**Status:** NOT STARTED

- A test holds a map write open, closes the pane, and reads the close question and the file after each answer
- A test holds a map write open and quits, and the outcome matches the quit decision
- The pane inspector's report during a held write matches the inspector decision

## Decision Log

- 2026-12-16: Drafted from the bug, which a triage run confirmed by trace. The user chose a proposal over a fix now,
  since the close, quit, and inspector decisions are linked.

## References

- `spec/bugs/20261212-dont-save-does-not-stop-a-map-write-already-under-way.md`
- `spec/bugs/20261212-a-tab-save-that-ends-after-its-window-closed-says-nothing.md`: how a late write's outcome reaches
  the user once its window has closed
