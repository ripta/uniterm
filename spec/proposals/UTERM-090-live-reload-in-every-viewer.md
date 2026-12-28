# UTERM-090: Live Reload in Every Viewer

**Status:** draft
**Created:** 2026-12-27
**Updated:** 2026-12-27

## Dependencies

- UTERM-089 M8 and M9 — watches run in the lookup helpers, and reads take turns for each drive. The new watches and
  reloads use both.
- UTERM-007 "Live reload" — the rule that this proposal carries to the other viewers.
- UTERM-070 — a viewer keeps its file when the new one fails to load.

## Impacts

- UTERM-006 "Navigation" — a folder listing is taken once, with Reload. This proposal replaces that with a list that follows the folder.
- UTERM-009 "Large files" — the loaded rows stay a snapshot. A changed file now starts a new load.
- UTERM-016 "A file that changes on disk while open" — stays as it is.

## Summary

Every viewer notices when its file changes on disk, and shows the new version by itself. The text and map viewers do so
today. The data and image viewers will do the same, however the file was opened.

## Motivation

A user who edits or regenerates a file beside its viewer sees the change in some viewers and not in others:

| Viewer | When its file changes on disk |
|---|---|
| Text | Loads the new version |
| Map | Loads the new version, or keeps unsaved edits and says that the file changed |
| Data | Shows the old rows. It says that the file was replaced only when that happened during the open or a read |
| Image | Shows the old image. It says that the file was replaced only when that happened during the open |

UTERM-006 and UTERM-009 record no reason for this about the file itself. UTERM-006 does give one for a folder: live
watching would reorder the list while the user steps or plays, and a network drive can drop events.

The data viewer cannot edit or save a file, so a reload there can lose no edits.

## Design Decisions (Settled)

### Every viewer follows its file in the same way

A viewer loads the new version when its file changes or is replaced on disk. How the file was opened makes no
difference. That covers a path clicked in a terminal, and a path with a link on the way.

Rejected: a rule of its own for files opened by a click, and for paths that hold a link. It would make viewers differ
for a reason that a user cannot see.

**Decided by:** user, 2026-12-27

### Tables load the new version by themselves

The table keeps its sort, filter, highlighted rows, and scroll position.

**Decided by:** user, 2026-12-27

### Images load the new version by themselves

The image on screen is replaced by the new version of the same file.

**Decided by:** user, 2026-12-27

### A map with unsaved edits is never reloaded over them

The map viewer already works this way, and it stays the one exception.

**Decided by:** user, 2026-12-27

### The text viewer's rules apply

The data and image viewers take the rules that UTERM-007 "Live reload" set, with no setting:

- The watch follows the path, and catches both a write in place and a save that renames a new file over the old one.
- A burst of changes gives one reload once the file is quiet. The last write is always loaded.
- The old content stays on screen until the new content is ready. A reload that fails keeps the old content and says so.
- A file that goes away keeps its content on screen, with a "Moved or deleted" segment until it is back.
- A tab that is off screen holds the change, and reloads once when it is shown.
- The watch stops when the tab closes.
- A reload never takes keyboard focus. A program's file is read again only within what the program may read at that time.

**Decided by:** new-proposal (autonomous), 2026-12-27

### An image keeps its view when its size is unchanged

Zoom and pan stay when the new version has the same pixel size. Otherwise the image goes back to fit. A slideshow goes on
playing, and its timer does not start over.

**Decided by:** new-proposal (autonomous), 2026-12-27

### The image viewer follows its folder

New images join the list, and deleted ones leave it. The image on screen stays, and the next step goes on from it. The
count and position can change while the user looks. The File Explorer follows its folder too. Reload Folder stays for
network drives that drop events.

Rejected: a note that the folder changed, with Reload Folder. One listing with Reload Folder, as UTERM-006 chose so that
the list never reorders under the user, which leaves it stale with no sign.

**Decided by:** user, 2026-12-27

### Highlights stay on the same rows, and a file that only grew is added to

A loaded row is known by its number in the file, whatever the sort or filter. uniterm stores no byte offset for a row. An
offset moves when a row is added above, as the number does, so it would tell nothing more.

- **A file that only grew.** Every row keeps its number, so every highlight stays. Only the new part is parsed, and the
  loaded rows stay in memory. uniterm makes a checksum of the bytes as it loads them. It takes a file as grown only when
  it is longer and its old part still has the same checksum. A last row that had no line end is read again. This holds for
  text formats with one row after the other, such as CSV. A workbook, and a JSON array, are rewritten as a whole.
- **Any other change.** A highlighted row stays highlighted when the row with the same number has the same content, or
  when exactly one row in the new file has the same content. Any other row loses the highlight, so a user never copies
  the wrong rows. The matching runs off the main thread.

Rejected: matching by row number alone, which highlights the wrong row after an insert. Checking only the end of the old
part of a grown file, which is faster, and misses an edit in the middle.

**Decided by:** user, 2026-12-27

### A table waits as long as its last load took before it reloads

The wait is at least a second. Small tables stay current, and a large one spends at most about half its time loading. A
log written without pause would otherwise keep a large table loading without end.

Rejected: at most once a second for every size, as for text. A note with Reload above a size, which would make large
tables behave differently from small ones.

**Decided by:** user, 2026-12-27

### The old table stays when memory cannot hold both

When the old and the new table do not fit in memory together, the old one stays on screen. The tab says that the file
changed, and offers Reload. Reload lets go of the old table first. Nothing the user sees goes away unasked.

Rejected: letting go of the old table by itself. The table would go blank, and could come back with fewer rows.

**Decided by:** user, 2026-12-27

## Design Decisions (Open)

None.

## Risks

- **A file that changes without pause keeps the disk and the processor busy** — likelihood: medium, impact: medium.
  Mitigation: one reload at a time, and a wait as long as the last load took.
- **A reload shows a file that is half written** — likelihood: medium, impact: low.
  Mitigation: the wait for a quiet file. A later write starts one more reload, so the last version always shows.
- **More watches use up the open file limit** — likelihood: low, impact: medium.
  Mitigation: the watches are held in the lookup helpers, which raise their own limit. M1 and M2 count them with many
  tabs open.
- **A network drive sends no change events** — likelihood: high, impact: low.
  Accepted: the text and map viewers have the same limit. A Reload command reads the file again.

## Milestones

### M1: Tables

**Status:** NOT STARTED

- A write in place, and a save that renames a new file over the old one, each show the new rows with no action
- The sort, filter, and scroll position stay after a reload
- After an edit, an insert, or a delete, a highlight stays only on a row that is found for certain
- Rows added at the end of a CSV file show with every highlight kept, and only the new part is parsed
- A file that changes without pause reloads no sooner than its last load took, and at least a second apart
- When memory cannot hold both tables, the old one stays, the tab says that the file changed, and Reload loads the new one
- A sorted column that is gone from the new file drops the sort, and the tab says so
- A reload that fails keeps the old rows and says why
- An off-screen tab reloads once when it is shown
- A program's table is never read outside what the program may read
- Reload is in the View menu on Cmd-R

### M2: Images

**Status:** NOT STARTED

- A changed or replaced image shows its new version with no action, whether it was opened alone or from a folder
- A step back to an image that changed shows the new version, not an earlier decode
- Zoom and pan stay when the pixel size is unchanged
- A slideshow goes on playing through a reload
- Cmd-R reads the image again
- A program's image, and each image listed later in its folder, is never read outside what the program may read, links
  included
- A reload that fails keeps the old image and says why

### M3: The image viewer's folder

**Status:** NOT STARTED

- An image that is added, removed, or renamed in the folder shows in the list with no action
- The image on screen never changes because of a change to the list
- A program's folder lists nothing outside what the program may read

### M4: The rule in the interface guidelines

**Status:** NOT STARTED

- `docs/interface-guidelines.md` states the rule for every viewer, with the map's exception and its reason
- One table of tests runs the same cases against all four viewers, for a clicked path and for a path with a link

## Decision Log

- 2026-12-27: Every viewer follows its file, however it was opened. The user asked that viewers behave the same, with a
  clear reason for any difference.
- 2026-12-27 (autonomous): The text viewer's live reload rules apply to tables and images. An image keeps its zoom and pan
  when its pixel size is unchanged.
- 2026-12-27: The image viewer follows its folder. UTERM-006 took one listing with Reload Folder.
- 2026-12-27: Highlights stay on the same rows, found by number and then by content. A file that only grew is added to.
- 2026-12-27: A table waits as long as its last load took before it reloads, and at least a second.
- 2026-12-27: When memory cannot hold both tables, the old one stays, with a note and Reload.
- 2026-12-27: Tables and images reload by themselves, and a map never reloads over unsaved edits.

## References

- UTERM-006, UTERM-007, UTERM-009, UTERM-016, UTERM-070, UTERM-089
- `spec/bugs/20261224-a-path-clicked-in-a-terminal-is-opened-again-after-its-check.md`
- `spec/bugs/20261227-a-refresh-of-a-table-clears-the-highlighted-rows.md`
