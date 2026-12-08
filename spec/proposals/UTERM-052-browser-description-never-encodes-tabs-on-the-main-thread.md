# UTERM-052: The Browser's Description Never Encodes Tabs on the Main Thread

**Status:** implemented
**Created:** 2026-11-22
**Updated:** 2026-12-08

## Dependencies

- UTERM-005, for the browser applet and its tab records

## Impacts

- UTERM-051 — "Where the typed decode runs" takes `describe()`'s `JSONValue` payload as its off-main step's input, and
  undo reopen decodes the description `describeAndClose` puts on the ledger. A fix here that changes when the payload is
  ready, or its type, amends that decision. See "This proposal settles now, against UTERM-051's settled payload form".
- UTERM-053 — it settles the tab cap, with no cap, and shares this proposal's record choke point. Its M1 depends on
  this proposal's M2, and routes the selection, insert, and remove sites through its declared change. This proposal's
  saved-state revision says only whether anything saved changed, not which tab. See "The applet keeps each tab's
  encoded record and counts its saved changes" and "No tab cap in this proposal".
- UTERM-059 — the terminal adopts the saved-state revision this proposal's M2 adds. It relies on the window comparing
  descriptions only for an applet with no revision, and on the revision's doc rule. See "The applet keeps each tab's
  encoded record and counts its saved changes".

## ADR Deviations

- ADR-08 "The main thread may do local work whose duration uniterm bounds", no carve-out: each save, and each
  `describe()`, builds the browser's tab array once on the main thread from each tab's kept record. The pass is
  pointer-sized per tab and encodes nothing. A pane has no tab cap, so the pass's size has no bound. The user accepted
  the copy this replaces on 2026-11-22, and chose this pass on 2026-11-22 in the UTERM-053 review. See "The applet
  keeps each tab's encoded record and counts its saved changes".
- ADR-08 "The main thread may do local work whose duration uniterm bounds", no carve-out: a pane close reads every
  loaded tab's history on the main thread, and converts nothing. So does the first `describe()` after the Pane
  Inspector opens, and any `describe()` after a history change, since each rebuilds the undo part. No cap bounds the
  loaded tabs. A restored tab loads only when the user selects it, so a restored pane holds one loaded tab until the
  user visits more. A read measured 0.011 to 0.030 ms a tab on 8 real loaded tabs, so 10,000 loaded tabs would cost 110
  to 300 ms. That range is extrapolated from 8 tabs. A one-sample upper estimate of the first describe minus the second
  was 0.212 ms a tab before this milestone, when it included the undo key build that is now removed. This milestone
  measured 0.019 ms beside it. The user chose this cost on 2026-11-22 at the review gate, over keeping undo entries
  current at each change. See "The save asks for the saved description alone".
- ADR-08 "The main thread may do local work whose duration uniterm bounds", no carve-out: the restore's main-thread
  build is not bounded here. It measured 153 ms, 1.4 s, and 7.3 s at 1,000, 10,000, and 50,000 tabs. UTERM-053 owns it
  and records it as its own deviation. Added 2026-12-08; see Decision Log.
- The layout writer is not a deviation. The save's snapshot is taken on the main thread, and the writer encodes the tab
  trees to bytes on a background queue.

## Summary

The browser applet stops encoding every tab record on the main thread each time the window asks for a description. A
change costs the description one tab's work on the main thread, and a save encodes nothing there. Two costs still grow
with the tab count: one pointer-sized pass over the kept records at each save, and a pane close's read of every loaded
tab's history, which converts nothing. A restore adopts a canonical stored tree as each tab's encoded record with no encode, and encodes any other tree off
the main thread. Amended 2026-12-08; see Decision Log. The close's cost is new
for a pane that sat quiet before it closed, since a save no longer prepares it. A map pane's save and change check stop encoding
its undo part too: a dirty pane's document, and any program pins.

## Motivation

`BrowserApplet.describe` builds its payload with `JSONValue(encoding:)`. That encodes every tab record to bytes and
decodes the bytes back into a `JSONValue` tree. The window asks for a description at every change the applet reports.
A page chooses how often its title changes. So each title change re-encodes the whole pane.

The path runs on the main thread. WebKit reports the new title through key-value observing. The applet's refresh sees
a changed title and reports a change to the window. The window calls `describe()` and compares the result with the
last saved description, so that a change the layout file does not hold is not a layout change. Each tab record holds
the tab's title, so the comparison usually finds a real change. The window then reports a layout change. After a quiet
second, or at most 10 s into a stream of changes, the save calls `describe()` again. The comparison needs to know
only whether one tab's record changed. It rebuilds and re-encodes every tab to find out.

The cost is linear and was measured on 2026-11-22 in a debug build. It is about 20 microseconds per tab.

| Tabs | Encode time |
|------|-------------|
| 1,000 | 21 ms |
| 10,000 | 197 ms |
| 50,000 | 988 ms |

At 1,000 tabs one title change already exceeds a 16 ms frame.

ADR-08 allows only local work whose duration uniterm bounds on the main thread. A pane has no tab cap, so this work has
no bound. The layout save already moved its encode and write off the main thread. The description that feeds it is
still built on the main thread.

The undo part of the description is cached until a tab's history or the closed tabs change. The tab records are not
cached. The bug is `20261122-browser-describe-reencodes-tabs-on-main-thread`.

## Design Decisions (Settled)

### This proposal settles now, against UTERM-051's settled payload form

Original question: whether this waits for UTERM-051's payload form. UTERM-051 was in design review, and might have
changed `AppletDescription`'s payload form. The candidates were settling now, settling after UTERM-051, and leaving the
description as it is.

Decision: settle now. UTERM-051 is accepted. Its settled "Where the typed decode runs" keeps the payload a `JSONValue`
tree, and each applet's off-main step decodes through that tree. No pending design changes the form.

Rationale: the wait has already ended, so the question has no live choice. Leaving the description as it is would drop
this proposal's goal, and it keeps a cost of about 21 ms per title change at 1,000 tabs on the main thread.

- The coupling now runs the other way. A fix here that changes when `describe()` returns its payload, or the payload's
  type, changes the input of UTERM-051's off-main step. Such a fix must say how it amends UTERM-051's settled decision.

### No tab cap in this proposal

Original question: whether a tab cap is in scope. A cap would bound every cost that grows with the tab count. It is a
scope addition, and it changes behavior a user can see. The candidates were no cap, settled here; no cap, settled in
UTERM-053 and inherited here; and a cap on tabs per pane with a stated value and a visible refusal.

Decision: this proposal adds no cap. Its fix bounds the description with no cap. It does not settle UTERM-053's own cap
question, which weighs a cap against that proposal's costs.

Rationale: a cap does not bound the panes it exists for. ADR-06 keeps version skew lossless per pane, so a pane restored
or undo-reopened over the cap keeps every tab and still pays every per-tab cost. A cap would also refuse the user's New
Tab, which UTERM-039 rests on having no cap. Settling the question for UTERM-053 would decide part of an unreviewed
draft's mechanism. Waiting on UTERM-053 would hold this proposal on a question its own design does not need.

Leaves undone: the other per-tab costs on the main thread still grow with the tab count. These are `refresh`'s walk and
the tab bar, which UTERM-053 owns, and the terminal's description, which encodes every tab at each call.

### The applet keeps each tab's encoded record and counts its saved changes

Original question: where the tab records get encoded. The candidates were a cache of the encoded records on the main
thread, kept per tab; a payload built off the main thread from copied records; both together; and comparing one tab
instead of the pane, through a change in the window's side of the applet contract. The review added dropping today's
rule that a description equal to the saved one is not a layout change.

Decision: the browser keeps each tab's encoded record, and the window learns of a saved change from a counter instead of
a comparison.

- Each tab keeps its record's encoded `JSONValue`. The tab's record setter acts only on a real change. On that change
  it rebuilds the tab's encoded record and moves the applet's saved-state revision at once. `describe()` and the saved
  description build the tab array from each tab's kept record when asked, in one pointer-sized pass. They stay
  synchronous, and the payload stays the `JSONValue` tree that UTERM-051 reads, so UTERM-051 is not amended. Amended
  2026-11-22, with UTERM-053; see Decision Log.
- The undo part's cache is removed. Once the save asks for the saved description alone, only a pane close builds the
  undo part, once per applet. See "The save asks for the saved description alone". Amended 2026-11-22; see Decision
  Log.
- The applet contract gains an optional saved-state revision, which is nil by default. The browser moves its revision
  at each tab's record change, from the record setter, and at each selection change, insert, and remove. Every
  write to the tab list, the selection, or a record moves it. UTERM-053's M1 later routes those writes through its
  declared change. Unsent-input marks, dialogs, and loading segments do not move it.
  Amended 2026-12-08; see Decision Log.
- The window records each pane's revision when it takes the save snapshot. At a change report it compares the pane's
  revision with the recorded one, and skips `describe()`. An applet with no revision keeps today's comparison of
  descriptions.
- A title change costs the description one tab's encode. Each save or `describe()` builds the tab array once, from the
  kept records. The pass is pointer-sized per tab and encodes nothing. It replaces the copy of a kept array at the
  first change after each save, which the user accepted on the main thread. See ADR Deviations. Amended 2026-11-22,
  with UTERM-053; see Decision Log.

Rationale: it is the only candidate whose per-change cost does not grow with the tab count and whose `describe()` stays
synchronous. The revision is compared with the one at the last save, not the last report. A report that reached no
saver, such as one after the quit save, still counts at the next save. The off-main builds make `describe()`
asynchronous and amend UTERM-051. Quit's save and an undo reopen right after a close need the payload at once, so they
would wait for the build on the main thread anyway. The cache alone keeps three walks of every tab per change: the
assembly, the undo part, and the window's deep comparison. Dropping the equal-description rule would write the file
every 10 s for a loading segment, an unsent-input mark, or a dialog, since the browser reports each of them. It would
change when every applet's changes save.

Leaves undone: the pass over the kept records at each save. `refresh`'s walk and the tab bar, which UTERM-053 owns. The
terminal's description, which still encodes every tab at each call, and keeps the window's comparison.

### The save asks for the saved description alone

Original question: how the save avoids building the undo part. The save called `describe()` and dropped the undo part.
After any tab's history change, the next save encoded every tab's WebKit history on the main thread and threw it away.
The candidates were a call for the saved description alone; keeping each tab's encoded undo entry; making the
description's undo part lazy; and accepting one undo encode per save. The review added splitting the contract so
`describe()` returns only the saved part and the close composes the undo part, and keeping the undo entries current at
each change.

Decision: the applet contract gains a call for the saved description alone. Its default returns `describe()` without the
undo part. The browser answers it from each tab's kept record and builds no undo part. The map answers it with its
payload description, and builds no undo part either. The save calls it. The window's change check calls it for an
applet with no saved-state revision, which includes the map. A pane close keeps calling `describe()`. Amended
2026-11-23; see Decision Log.

Rationale: it removes the undo encode from every save of the browser and the map. The map's answer is an addition the
user chose on 2026-11-23. With the save and the change check moved off
`describe()`, a close is the browser's only caller of the undo part, once per applet. So its cache never hits, and the
cache is removed instead of rekeyed. A lazy undo part loses history: the close drops each never-loaded tab's restored
history right after `describe()`, so a part evaluated later finds nothing. It would also change a shared `Sendable`,
`Equatable` type that UTERM-051 reads. Kept undo entries still walk every tab at each save, and they add an index
alignment that a missed move would break. Splitting the contract makes the two calls unable to disagree, but it moves
the terminal's and the text viewer's undo parts too, which is a scope addition.

Leaves undone: a pane close reads and encodes every loaded tab's history on the main thread, while the user waits on
the close. Today a save fills the undo cache and each tab's kept history read. So closing a pane that sat quiet for a
second reads and encodes no history today, though it encodes every tab record. Under this decision nothing fills either
cache before the close, so that close's history cost is new. The total main-thread work drops, but the history work
moves from a deferred save to the close. Bug `20261122-browser-close-encodes-every-tab-history-on-main-thread` tracks
it. Other applets keep building their undo
parts at each save, since only the browser and the map answer the new call. A dirty map pane's close still
base64-encodes its document and base on the main thread, as today. Bug
`20261121-edited-map-past-size-bound-saves-but-cannot-reopen` tracks the missing bound on an edited document.

**Pending override:** the stated cost is out of date, and the user's choice itself stands. Nothing is recommended
against it. Since the 2026-11-23 fix, a close reads each loaded tab's history and converts nothing. The Leaves undone
line should say: "a pane close reads every loaded tab's history on the main thread, while the user waits on the close.
It converts nothing, since the undo part holds the applet's own value unconverted. Today a save fills the undo cache and
each tab's kept history read. So closing a pane that sat quiet for a second reads no history today, though it encodes
every tab record. Under this decision nothing fills either cache before the close, so that close's read is new. The
total main-thread work drops, but the history reads move from a deferred save to the close. The bug tracked the encode,
and its fix removed it." The Rationale's first sentence should say: "it removes the undo part's build from every save
of the browser and the map." Recorded by work-queue (best guess), awaiting the user's answer.

**Pending override, second part:** the Rationale's second sentence says "a close is the browser's only caller of the
undo part, once per applet". That is false while the Pane Inspector is open. The inspector describes the applet on every
pane change and on a poll, and each description builds the undo part. The sentence should say: "a close is the only
caller on the window's save path, once per applet. The Pane Inspector also calls it while it is open." The same claim
sits in the bullet "The undo part's cache is removed" under "The applet keeps each tab's encoded record and counts its
saved changes", where "only a pane close builds the undo part" should read the same way. Recorded by work-queue (best
guess), awaiting the user's answer. The choice itself stands.

## Design Decisions (Open)

None.

## Risks

- **The cached payload drifts from `BrowserDescription`'s coding, and the layout file loses a field** — likelihood:
  medium, impact: medium.
  The applet assembles the payload from cached parts instead of encoding `BrowserDescription`. A field added later
  could be left out of the cached form.
  Mitigation: an M2 test compares the cached payload with `JSONValue(encoding:)` of the same `BrowserDescription`,
  after each kind of change, for a fixture with every field set.
- **A saved change that does not move the revision leaves the layout stale** — likelihood: low, impact: medium.
  The layout file keeps the old state until another change or quit saves it. A crash before then loses it.
  Mitigation: the revision moves from every write to the tab list, the selection, or a record. Amended 2026-12-08; see
  Decision Log. An M2 test
  changes a background tab's title and URL, the selection, and adds and closes tabs, and checks that each reaches the
  next saved layout.
- **A record change that bypasses the record setter leaves the revision unmoved** — likelihood: low, impact: medium.
  UTERM-053 drops `refresh`'s comparison, so the record setter is the revision's only source for record changes.
  Records change at two sites today: the title and the committed URL. The commit sets the record, and the tab then
  reports a state change at once. Amended 2026-12-08; see Decision Log.
  Mitigation: the record is `private(set)` on the tab, so every change goes through the setter. M2's revision test
  covers a commit with no later title event, and an equal title moves nothing.

## Milestones

### M1: Measure the full description

**Status:** DONE

Amended 2026-12-08; see Decision Log.

The scratch measurement covered the encode alone.

- The cost of a full `describe()` is recorded for 1,000, 10,000, and 50,000 tabs, in the As built block
- The cost of the pass over 50,000 kept encoded records, as each save and `describe()` makes it, is recorded in the
  As built block. The applet keeps no encoded records until M2, so the pass is timed through a stand-in of the same
  shape. M2 times the real call again
- The cost of a pane close's `describe()` with 1,000 and 10,000 restored tabs that each hold a history record is
  recorded in the As built block. Today's close after a quiet second is recorded beside it, split into the record
  encode and the undo part, so the two can be compared. The WebKit read per loaded tab is taken from a small group of
  real loaded tabs, and the cold close with loaded tabs is derived from it

**As built:**

Debug build, 2026-12-08. Each row prints one `DESCRIBE-SCALE` line from `BrowserDescribeScaleTests`, and the tests
assert counts, never times. A tab record is a 50-byte URL and a 25-character title, the shape of the first
measurement. A time is the fastest of 5 runs, unless the row says it is a single sample. The table gives the last of
two runs. The first run agreed within about 10% on the 1,000 and 10,000 rows. The last run shared the machine with a
full package run, so its times run a little high.

| Row | Tabs | Time | Command |
|-----|------|------|---------|
| Full `describe()` | 1,000 | 20.3 ms | 1 |
| Full `describe()` | 10,000 | 206.9 ms | 1 |
| Full `describe()` | 50,000 | 965.0 ms | 1 |
| Record encode alone | 1,000 | 19.8 ms | 1 |
| Record encode alone | 10,000 | 203.8 ms | 1 |
| Record encode alone | 50,000 | 1,017.0 ms | 1 |
| Pass over kept records, stand-in | 50,000 | 3.2 ms, 0.063 µs a tab, derived | 1 |
| Today's quiet close, a cache hit, restored history | 1,000 | 21.6 ms | 1 |
| Today's quiet close, a cache hit, restored history | 10,000 | 209.9 ms | 1 |
| Record encode alone, beside the close | 1,000 | 21.3 ms | 1 |
| Record encode alone, beside the close | 10,000 | 213.2 ms | 1 |
| Cold close, no WebKit reads, 3 single samples | 1,000 | 21.8, 21.4, 21.9 ms | 1 |
| Cold close, no WebKit reads, 3 single samples | 10,000 | 205.3, 214.2, 209.6 ms | 1 |
| Undo part's build, cold minus encode, derived, 3 single samples | 1,000 | 0.5, 0.1, 0.7 ms | 1 |
| Undo part's build, cold minus encode, derived, 3 single samples | 10,000 | -7.9, 0.9, -3.6 ms | 1 |
| First WebKit read per loaded tab, one sample each | 8 real tabs | 0.011 to 0.030 ms, mean 0.015 ms | 1 |
| Repeat WebKit read per loaded tab, a lower bound | 8 real tabs | mean 0.012 ms | 1 |
| First describe minus second, per tab, derived, one-sample upper estimate | 8 real tabs | 0.212 ms | 1 |

Command 1 is `UNITERM_BROWSER_DESCRIBE_COST=1 make test-package-select PACKAGE_TESTS='BrowserDescribeScaleTests'`.
Every test in the file skips without the variable, so an ordinary package run pays nothing. The gated file took 60.9 s
whole in a debug build. Its 50,000-tab test took 36.7 s of that, and its setup alone took about 11 s when last
measured separately, in the lookahead plan. `TEST_TIME_LIMIT` stayed at 120. The close and WebKit rows need the
sandbox off for WebKit.

- Ratios, derived. A full `describe()` costs the record encode and about nothing more. The 50,000 row came out below
  the encode, which is noise. The record encode is about 20 µs a tab. The stand-in pass is about 300 times cheaper than
  the encode at 50,000 tabs. A pass of this shape is the cost M2 leaves in `describe()`.
- The quiet close is today's close after a save filled the undo cache, so its undo part is a cache hit. The row is
  what today's quiet close pays, and it is the record encode plus the key build and compare. It says nothing about
  building the undo part.
- The undo part's build is the cold close minus the record encode, taken per sample. At 1,000 tabs it is 0.1 to
  0.7 ms. At 10,000 tabs the samples run from -7.9 to 0.9 ms, so the build is not distinguishable from zero and sits
  within the run-to-run spread of the encode. Read it as under about 1 µs a tab. A cold close with restored tabs costs
  about the record encode, as the quiet one does.
- A restored tab hands back its stored record and skips WebKit, so the cold rows leave out the read. A cold close
  with N loaded tabs adds N first reads, which is 0.015 ms a tab times N at the mean. At 10,000 tabs that is about
  150 ms. That figure is extrapolated from 8 tabs. The derived 0.212 ms per tab is an upper estimate from one
  sample. It also holds the undo key build, the undo part's build, and first-use costs. The repeat read is a lower
  bound, since each tab's first read had already happened.
- The read counts are asserted. Each of the 8 tabs in the first group reads once on its first read and once more on
  the repeat. In the second group the first describe reads each tab once, and the next describe reads none. That 0
  holds while a tab keeps its read, which M2 does not change.
- The three stale checks are in the Decision Log entry for 2026-12-08. The stand-in pass is the one place the row
  measures something M2 has not built.

### M2: Bound the description's main-thread cost

**Status:** DONE

Amended 2026-11-23; see Decision Log.

- A test shows that a burst of title changes costs the window's change check no more per change at 10,000 tabs than at
  10 tabs. Counts prove it: no description and no undo part is built, and only the changed tab encodes. `describe()` and
  a save are timed apart, since each pays the accepted pass over the kept records. `refresh()` is timed alone as the
  baseline UTERM-053 starts from, and the tab bar's timing passes to UTERM-053, which owns the tab bar and re-measures
  it. The times are printed in the As built block and never asserted. A record change
  rebuilds only its own tab's encoded record. The structure shows there is no search through the tabs: the tab's own
  setter does the rebuild, and a per-tab encode count shows no other tab touched. Amended 2026-12-08; see Decision
  Log.
- A test shows that the restoring init gives each tab its encoded record once, and that the first save after a restore
  encodes nothing. A stored tree that equals the canonical tree for its decoded record is adopted as it is, with no
  encode. Any other, such as one with an explicit null or a key this build does not know, is encoded in the restore step
  off the main thread. The restore's time is recorded in the As built block. Amended 2026-12-08; see Decision Log.
- A test closes a pane right after a page finishes loading in a background tab, with no other history change. An undo
  reopen brings back the history as it stood after the finish
- A test replaces a pane's applet through the pane area, since the window's own replace is private, and runs a window
  that has never saved, as a second instance does. A change report from a pane with no recorded revision, or one
  recorded from another applet, counts as a layout change. Amended 2026-12-08; see Decision Log.
- The saved-state revision's doc comment says that an applet adopting it moves it before every report of a change to
  its saved description
- A test shows that the cached payload equals `JSONValue(encoding:)` of the same `BrowserDescription` after a title
  change, a URL change, a tab added and closed, and a selection change, for a fixture with every field set
- A test changes a background tab's title and URL, the selection, and adds and closes tabs. Each one moves the revision
  and reaches the next saved layout. A change to a loading segment alone moves nothing and is not a layout change
- A test shows that an applet with no saved-state revision keeps today's comparison of descriptions
- A test shows that a save builds no undo part after a history change, and that an undo reopen still brings back each
  tab's history
- A test shows that the saved description alone equals `describe()` without its undo part, after each kind of change
  in the payload test above
- A test shows that a commit with no later title event moves the revision, and that assigning an equal title moves
  nothing
- The call for the saved description alone is a requirement of the applet protocol, with a default. A test shows that
  the window's save, through the applet type it holds, reaches the browser's own answer
- A map test shows that the map's saved description alone equals `describe()` without its undo part, for a dirty pane
  and for a clean pane. The map implements the protocol requirement itself, not the default. The existing reopen tests
  for unsaved pins stay green. Amended 2026-12-08; see Decision Log.
- The kept history read on each tab has a stated current user, the Pane Inspector, which describes the applet on every
  pane change and on a poll. The doc comment that says the applet keys a kept description on `historyVersion` is
  removed with `historyVersion`, which loses its only reader. Amended 2026-12-08; see Decision Log.
- The revision test covers a selection change and a tab added and closed, as well as the two record sites. It passes
  before and after UTERM-053 routes those sites through its declared change

**As built:**

The bound under ADR-08, in one line. A change costs the description one tab's encode on the main thread. A save costs
one pointer pass over the kept records, and encodes nothing. The pane close still reads every loaded tab's history on
the main thread. No cap bounds the loaded tabs, so it is listed under ADR Deviations, with the user's 2026-11-22 choice.
After the snapshot, the layout writer encodes the tab trees to bytes off the main thread. `LayoutSaver.saveNow()` takes
the snapshot on the main actor and hands it to `LayoutWriteQueue.submit` (`LayoutSaver.swift:116-121`, `:170`). That queue
runs `LayoutStore.save` on the `dev.uniterm.layout-save` queue (`LayoutSaver.swift:156`, `:179`), where
`LayoutCodec.encode` runs (`LayoutStore.swift:290-293`). The main thread does only the one pointer pass.

- The window decides a layout change from the pane's revision, and it builds no description for a browser pane. Each
  pane's record of the last save holds the applet weakly, so a replaced applet at the same revision still counts as a
  change. A map pane and every other applet with no revision keep the comparison of saved descriptions, now through
  the saved description alone.
- The move first sat on the line after each operation's first write to the tab list or the selection, at seven sites.
  The completeness test plays the window's rule against the real applet through every command. It was seen to fail with
  the move omitted from the tab removal, and with the move placed after the load in a select. The full package run
  then hit the `refresh` tripwire in the debugger's pop-up test. That path inserts the tab, then a report caused by the
  opener releasing its debugger consumes the move, and the selection write after it had no move of its own. The move
  now sits in `didSet` observers on the tab list and the selection, so every write moves it and no site can omit it.
  The two omission experiments above were made against the call-site moves. With observers, the test fails only if an
  observer's move or the record setter's move is removed. Removing the selection observer's move was run once: the
  suite's script test hit the `refresh` tripwire and aborted the process, which the debug build shows before the test's
  own assertion. A release build was not run, so the test's own assertion on that experiment was not seen.
  The seven explicit calls are gone. `refresh` keeps a tripwire, which asserts and moves the revision when a changed
  report finds no move. UTERM-053 drops `refresh`'s comparison and takes the tripwire with it. The pop-up test is the
  regression test, and it crashed before the change. Amended 2026-12-08; see Decision Log.
- A tab's commit is one assignment of the whole record, so its setter fires once.
- The kept history read stays, with the Pane Inspector as its user. The undo key and `historyVersion` are gone.
- A restore adopts a stored tree only when it equals the canonical tree for its record. Otherwise the restore step
  encodes it off the main thread. The test for a stored tree with an explicit null and an unknown key sees one re-encode.
- Bugs `20261122-browser-describe-reencodes-tabs-on-main-thread` and `20261122-map-describe-encodes-document-at-every-save`
  are closed as fixed.
- The restore's main-thread build is not new and not bounded. The 140 µs a tab is the whole restoring init divided by the
  tab count. It covers the tab objects, their wiring, and the first `refresh()`, which makes the tab bar create one item
  view per tab. The `refresh` row below times the same walk. UTERM-053 owns it. No bug file is written.

Debug build, 2026-12-08, the same rows and shapes as M1, from `UNITERM_BROWSER_DESCRIBE_COST=1 make test-package-select
PACKAGE_TESTS='BrowserDescribeScaleTests'`. A time is the fastest of 5 runs unless a row says otherwise. The tests assert
counts, never times. M1's figure is beside each row. The run shared the machine with another agent's builds.

| Row | Tabs | M1 | M2 |
|-----|------|----|----|
| Full `describe()` | 1,000 | 20.3 ms | 0.25 ms |
| Full `describe()` | 10,000 | 206.9 ms | 3.0 ms |
| Full `describe()` | 50,000 | 965.0 ms | 17.9 ms |
| Saved description alone, the pass over kept records | 1,000 | | 0.064 ms |
| Saved description alone, the pass over kept records | 10,000 | | 0.97 ms |
| Saved description alone, the pass over kept records | 50,000 | 3.2 ms, stand-in | 5.2 ms |
| Record encode alone, no longer on any save | 1,000 | 19.8 ms | 19.5 ms |
| Record encode alone, no longer on any save | 10,000 | 203.8 ms | 195.2 ms |
| Record encode alone, no longer on any save | 50,000 | 1,017.0 ms | 979.3 ms |
| One record change: one tab's encode | 10 and 10,000 | | 18.6 µs and 19.5 µs |
| `refresh` alone, UTERM-053's baseline | 10 | | 0.14 ms |
| `refresh` alone, UTERM-053's baseline | 1,000 | | 12.7 ms |
| `refresh` alone, UTERM-053's baseline | 10,000 | | 140.7 ms |
| `refresh` alone, UTERM-053's baseline | 50,000 | | 722.0 ms |
| Restore step, off the main thread, 0 re-encoded | 1,000 | | 3.7 ms |
| Restore step, off the main thread, 0 re-encoded | 10,000 | | 36.3 ms |
| Restore step, off the main thread, 0 re-encoded | 50,000 | | 182.1 ms |
| Restore build, main thread, 0 encoded | 1,000 | | 153.3 ms |
| Restore build, main thread, 0 encoded | 10,000 | | 1,379.1 ms |
| Restore build, main thread, 0 encoded | 50,000 | | 7,257.0 ms |
| First save after a restore, 0 encoded | 1,000, 10,000, 50,000 | | 0.07, 0.77, 5.9 ms |
| Cold close, restored history, 3 single samples | 1,000 | 21.4 to 21.9 ms | 0.18 to 0.26 ms |
| Cold close, restored history, 3 single samples | 10,000 | 205.3 to 214.2 ms | 2.2 to 2.3 ms |
| Second close, on the same applet | 1,000 | 21.6 ms, a cache hit | 0.19 ms |
| Second close, on the same applet | 10,000 | 209.9 ms, a cache hit | 2.1 ms |
| First WebKit read per loaded tab, one sample each | 8 real tabs | mean 0.015 ms | mean 0.017 ms |
| Repeat WebKit read per loaded tab, a lower bound | 8 real tabs | mean 0.012 ms | mean 0.011 ms |
| First describe minus second, per tab, one-sample upper estimate | 8 real tabs | 0.212 ms | 0.019 ms |

- The window's change check is a comparison of two integers, and a test counts that it builds no description. It has
  no time row, since it calls no applet code that grows with the tabs.
- The cold close is now the undo part's build alone, because no record encode is left in it. At 10,000 restored
  history records it is about 2 ms. A cold close with N loaded tabs still adds N first reads at about 0.015 ms each.
  That is about 150 ms at 10,000 loaded tabs, extrapolated from 8 tabs. The 150 ms is at the mean, and the spread of
  first reads, 0.011 to 0.030 ms, gives 110 to 300 ms. It is the cost the ADR Deviations entry names.
- Each describe and each close builds the undo part again, since nothing keeps it. The history reads stay kept, so the
  second close reads nothing.
- The "burst of title changes" check is proved by counts at 10 and 10,000 tabs. After 20 title changes the changed tab
  encoded 20 times, no other tab encoded, and no description or undo part was built.

## Decision Log

- 2026-11-22: Filed as a draft from bug `20261122-browser-describe-reencodes-tabs-on-main-thread`. The user asked for a
  proposal, and said it need not wait for UTERM-051's review.
- 2026-11-22: Traced why every title change pays the encode, and added the one-tab comparison as a candidate under
  "Where the tab records get encoded".
- 2026-11-22: Review start: 2 milestones, 0 settled decisions, 2 risks, no `**Live after:**` lines or row gates, no
  out-of-scope statements; the user asked for an autonomous review of the three open questions. Baseline is the commit
  "Trace UTERM-052's per-title encode and add the one-tab comparison".
- 2026-11-22: This proposal settles now, since UTERM-051 is accepted and keeps the payload a `JSONValue` tree.
  Converged in 1 pass (autonomous). Correction of fact: the question said "UTERM-051 is in design review. It may change
  `AppletDescription`'s payload form." The Impacts entry said UTERM-051 "may change `AppletDescription`'s payload
  form". Both now name the real coupling, which runs from this fix to UTERM-051. Added UTERM-053 to Impacts.
- 2026-11-22: No tab cap in this proposal, and UTERM-053 keeps its own cap question. Converged in 2 passes
  (autonomous). The recommendation moved from settling the cap here for UTERM-053 too, once the critique showed that
  would decide part of an unreviewed draft's mechanism.
- 2026-11-22: The browser keeps each tab's encoded record and an assembled tab array, the undo key becomes a counter,
  and an optional saved-state revision on the applet contract replaces the window's per-change comparison. Converged
  in 1 pass (autonomous). The recommendation moved from a flag on each change report to a revision compared with the
  one at the last save, once the critique showed a flag can lose a change that reached no saver. The critique added
  that option.
- 2026-11-22: The user accepted the copy of the kept tab array at the first change after each save, as an ADR-08
  deviation. The other choices were building the payload off the main thread, which amends UTERM-051 and still makes
  quit and undo wait, and the cache alone, which keeps three walks of every tab per change.
- 2026-11-22: Dropped the risk that an off-main build reorders descriptions, since no description is built off the
  main thread. Replaced the stale-title risk with the risk that the cached payload drifts from the encoded one, and
  added the risk that a saved change does not move the revision (autonomous). M2's first check said "a burst of title
  changes costs the main thread no more per change at 10,000 tabs than at 10 tabs". `refresh` walks every tab per
  change, and UTERM-053 owns it, so no fix here could pass that check. It now times the description path alone. Routed
  the critique's checks to M1 and M2.
- 2026-11-22: The whole-proposal review found that each save still builds and drops the undo part, which encodes every
  tab's history on the main thread after any history change. Added "How the save avoids building the undo part" as an
  open question (autonomous). Added the risk that UTERM-053 reshapes the comparison the revision moves from. Routed four
  checks to M2: a finish-only history change reaching undo, a pane with no recorded revision, the first change after a
  save, and the revision's doc rule. Correction of fact: the rationale rejected dropping the equal-description rule
  because "the save would still encode every tab on the main thread". With the per-tab cache it would not. It is now
  rejected because the browser reports loading segments, unsent-input marks, and dialogs, so each would write the file.
  Motivation now says the save waits for a quiet second.
- 2026-11-22: The save asks for the saved description alone, through a new contract call whose default drops the undo
  part. Converged in 1 pass (autonomous). The critique added splitting the contract, which is a scope addition, and
  keeping undo entries current at each change.
- 2026-11-22: Amended "The applet keeps each tab's encoded record and counts its saved changes" (autonomous). It said
  "The undo part's cache key becomes a counter. It moves on any tab's history change, on a tab added, closed, or moved,
  and on a change to the closed tabs." Once only a close builds the undo part, the cache never hits, so it is removed.
  M2's undo check said "the undo part is encoded again only after a tab's history or the closed tabs change". It now
  checks that a save builds no undo part. Routed a close-time measurement to M1 and an equality check to M2.
- 2026-11-22: The re-check pass found that a close of a quiet pane gets slower than today. A save no longer fills the
  undo cache or each tab's kept history read, so the close reads and encodes every loaded tab's history (autonomous).
  The Summary and the save decision's Leaves undone line now say so, and M1 records today's close beside the new one.
  The decision stands for now, and goes to the review gate. Routed three checks to M2: the saved-description call is a
  protocol requirement, the dead kept read and doc comment go, and the revision test covers every saved change kind.
  Correction of fact: the Leaves undone line said the close "still encodes every tab's history once" and takes on reads
  "for each tab whose history changed since its last read". With no save reading first, that is every loaded tab.
- 2026-11-22: The final re-check pass converged. Correction of fact: the Leaves undone line said today's quiet close
  "costs today nothing beyond wrapping the cached part". It still encodes every tab record. M1 now splits today's close
  into the record encode and the undo part.
- 2026-11-22: Risk review found nothing to add (autonomous). Each risk carries a likelihood, an impact, and a
  mitigation. None is high in both. The new contract members ship in one binary, and the layout file's bytes do not
  change, so no decision is a one-way door. The in-flight UTERM-053 is already a risk.
- 2026-11-22: Review gate: kept "The save asks for the saved description alone". The user chose to pay the history
  read and encode at a pane close, over keeping undo entries current at each history change, and over letting saves
  keep building the undo part.
- 2026-11-22: ADR candidate (cuts across the system): a change report never makes the window rebuild an applet's whole
  description. Declined: applies ADR-08 "The main thread never waits on work whose duration uniterm does not bound",
  and only the browser adopts the revision.
- 2026-11-22: Accepted.

- 2026-11-22: Amended with UTERM-053, by the user's choice in that proposal's review. UTERM-053 drops `refresh`'s
  comparison, which this proposal's revision moved from. Each tab's record setter now rebuilds that tab's encoded record
  and moves the revision on a real change. Selection, inserts, and removes move it through UTERM-053's declared change.
  The kept assembled array is gone: finding a changed tab's element in it needs a scan of every tab, since a change
  names a tab, not an index. The description builds the array from the kept records at each call instead. The ADR-08
  deviation, the risk on UTERM-053's reshape, and M2's checks are updated to match.
- 2026-11-22: Followed UTERM-053's coherence pass. This M2 builds the record setter and moves the revision at today's
  selection, insert, and remove sites, so it works without UTERM-053. Fixed the text left from the kept array in the
  Summary, Leaves undone, and the stale-revision risk. Dropped "moved" from the checks, since the browser has no tab
  move. The burst check now times only the window's change check, since `describe()` pays the array pass. Added a check
  that a restore builds each encoded record once and the first save encodes nothing.
- 2026-11-22: Followed UTERM-053's re-check. A restore gives each tab its encoded record once, about 20 µs per tab, so
  the Summary names it and M2 reuses the stored payload's tree for a record validation leaves unchanged. M1 measures
  the pass over the kept records instead of the removed array's copy.
- 2026-11-22: Scheduled as UTERM-052 M1-M2 in queue.md.
- 2026-11-23: (addition) From the triage of bug `20261122-map-describe-encodes-document-at-every-save`. The user chose
  to add the map's answer to M2. Amended "The save asks for the saved description alone": it said only the browser
  answers the new call, and its Leaves undone line said the bug tracks the map's undo encode at each save. The map now
  answers with its payload description and builds no undo part. The Summary says so, and M2 gained a map check.
- 2026-11-23: A design-critic pass on the map amendment found it sound. Dropping the map's undo part from the save and
  the change check loses nothing, and a map pane's close costs what it costs today. Corrections of fact: the Summary
  and M2's map check said only a dirty pane's undo part was dropped. A clean pane holding program pins encodes its
  command layers there too, so both now name it. The rationale said the decision "adds no scope". It now names the
  map's answer as the user's addition, and the split option no longer lists the map. M2's map check said "a save and a
  change check of a dirty map pane build no undo part", which no map test can observe. It now checks the equality for
  both kinds of pane, and that the map answers the call itself. The generic check covers the window's side. Leaves
  undone now names the dirty map close's encode and the open bound bug.
- 2026-12-08: (work-queue, override pending) The save decision's text is stale, and the user's 2026-11-22 gate
  choice to pay the history cost at the close stands. Its Leaves undone line says a close "reads and encodes every
  loaded tab's history", that a quiet close "reads and encodes no history today", and that the bug "tracks it". Its
  Rationale says the decision "removes the undo encode from every save". The fix for bug
  `20261122-browser-close-encodes-every-tab-history-on-main-thread` on 2026-11-23 made the undo part hold the applet's
  own value unconverted, so a close reads each loaded tab's history and converts nothing. The text is left as the user
  chose it. A `**Pending override:**` line under the decision gives the corrected wording. Nothing is recommended
  against the user's choice. The user answers it at the end of the run.
- 2026-12-08: (work-queue, best guess) M1 corrected three stale facts, as corrections of fact. The save decision's own
  stale text is the entry above.
  1. The Summary said a close's "read and encode of every loaded tab's history". It now says the close reads every
     loaded tab's history and converts nothing.
  2. M1's third check said "1,000 and 10,000 loaded tabs". A loaded tab needs a live web view, so no test holds 10,000.
     It now measures restored tabs that hold a history record, takes the WebKit read from 8 real loaded tabs, and
     derives the cold close.
  3. M1's second check timed "the pass over 50,000 kept encoded records". The applet keeps none until M2. M1 times a
     stand-in of the same shape, and M2 times the real call again.

  M2's scope does not change. Its checks that a save builds no undo part and that undo reopen restores each history
  hold as written, and the saved description alone still skips the key build and the reads.
- 2026-12-08: (work-queue, best guess) M2 amended five checks, one risk, and one As built note, as corrections of fact
  and narrowing, each with its marker. The save decision is the user's and is not reworded. Its entry is the next one.
  1. The map check said "for a dirty pane and for a clean pane holding command layers". Command layers no longer exist
     in the sources. The check now covers a dirty pane and a clean pane, and the reopen tests "for unsaved pins and
     command layers" are now "for unsaved pins".
  2. The third risk said "The commit sets the record without notifying the applet until a later state change." The
     commit reports a state change at once, after it sets the record. The risk's test stays.
  3. The burst check said "costs the window's change check no more per change at 10,000 tabs than at 10 tabs" and "with
     no search through the tabs". Counts prove the first and the structure proves the second, and the times are printed
     and not asserted, so a slow machine never fails the test.
  4. The kept history read check said the read and the `historyVersion` doc comment "are each removed or given a stated
     current user". The Pane Inspector describes the applet on every pane change and on a poll, and each description
     reads every tab's history, so the read stays with that user stated. `historyVersion` loses its only reader and goes.
  5. The replaced-applet check said "A test replaces a pane's applet". The window's own replace is private to the
     launcher, so the test replaces it through the pane area.
  6. The restore check said "A stored record that validation leaves unchanged takes its encoded form from the stored
     payload's tree, with no encode." A stored tree may hold an explicit null or an unknown key, which a fresh encode
     never writes, and validation does not look at them. The tree is adopted only when it equals the canonical tree for
     its decoded record. A field added to the record later makes every stored tree unequal, so each is encoded and the
     result stays right.
  7. The As built note on where the revision moves said the move sits at seven call sites. A pop-up test caught a
     write after a mid-operation report with no move. The move is in `didSet` observers on the tab list and the
     selection instead. The proposal's decision text says the move happens at each selection change, insert, and remove,
     which still holds.
  The ADR Deviations section gained an entry for the pane close's history reads, since M2 states the bound and nothing
  bounds the loaded tabs.
- 2026-12-08: (work-queue, override pending) The save decision's Rationale says "a close is the browser's only caller of
  the undo part, once per applet". That is false while the Pane Inspector is open, since it describes the applet on every
  pane change and on a poll. The decision is the user's, so its text is left as it is. The second paragraph of its
  `**Pending override:**` line gives the corrected wording, and covers the same claim in the bullet "The undo part's
  cache is removed", which reads "only a pane close builds the undo part". Nothing is recommended against the user's
  choice. The user answers it at the end of the run.
- 2026-12-08: (work-queue, best guess) Amended M2's first check. It said "`refresh` and the tab bar are timed apart
  too, since UTERM-053 owns them." Nothing times the tab bar. M2 times `refresh()` alone as the baseline, and the tab
  bar's timing passes to UTERM-053, which owns the tab bar and re-measures it. Also amended, since the revision's
  decision was settled by the review in (autonomous) entries: the decision said M2 "moves it at today's selection,
  insert, and remove sites", and the second risk's mitigation said it moves "from the selection, insert, and remove
  sites". Both now say every write to the tab list, the selection, or a record moves it, since the moves sit in
  observers. The Summary said "A restore also gives each tab its encoded record once." It now says a canonical stored
  tree is adopted with no encode and any other is encoded off the main thread.
- 2026-12-08: (work-queue, best guess) Recorded the restore's main-thread build as not bounded here. It measured 153 ms,
  1.4 s, and 7.3 s at 1,000, 10,000, and 50,000 tabs. UTERM-053 owns it and lists a restore under its own ADR
  Deviations. That text quotes 7 ms for 10,000 tabs, which measures the tab objects alone, on 2026-11-22. This
  measurement is the whole restoring init, with the wiring and the first `refresh()`, which makes the tab bar create one
  item view per tab. The two figures measure different things. UTERM-053's milestone re-measures both. UTERM-053 is not
  edited here.

## References

- ADR-08: UI responsiveness
- Bug `20261122-browser-describe-reencodes-tabs-on-main-thread`
- UTERM-051: the launch reads the layout off the main thread
- UTERM-053: the browser's per-tab work never grows with the tab count on the main thread
- UTERM-039: a controller's browser tabs are not capped
- Bug `20261122-browser-close-encodes-every-tab-history-on-main-thread`
- Bug `20261122-map-describe-encodes-document-at-every-save`
- Bug `20261122-terminal-describe-encodes-every-tab-at-each-change`
- UTERM-059: the terminal's change check never encodes every tab
