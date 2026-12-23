# UTERM-062: Tabs in the Viewers

**Status:** implemented
**Created:** 2026-11-26
**Updated:** 2026-12-11

## Dependencies

- UTERM-006, UTERM-007, UTERM-008, UTERM-009: the image, text, map, and data viewers that gain tabs
- UTERM-013: applet-declared commands and keys, Close Tab or Pane, and Reopen Closed Tab or Pane
- UTERM-015: the pane-local Open, drops, the source-replacing contract every viewer adopts, and the read scope that
  hides a user's files from programs
- UTERM-063: every wire at version 0, so the viewers' commands change meaning in place
- UTERM-064: every program command names its target, and how a program finds a tab to name
- UTERM-018: routed opens that land on an existing viewer pane. Until its M3 lands, a routed open makes a new pane, as
  UTERM-015 says, and only the pane-local Open, Cmd-T, and drops reach an existing pane

## Impacts

- UTERM-009 — "Large files": "One memory budget covers every data viewer pane together" becomes a budget for each file.
  UTERM-009 is implemented, so on acceptance it gains a "Superseded in part by UTERM-062" marker there. M1's check that a
  drop of several files is refused with a message also changes: several files open as several tabs.
- UTERM-018 — accepted, not started. Its Summary's "a viewer replaces its document" becomes "a viewer adds a tab" for
  the user's opens. Its batch rule gives each file of a Finder batch a capable pane the batch has not used, and splits
  new panes for the rest, because "walking each file alone would replace one viewer 20 times". Once opens add tabs, that
  rationale is gone, and a batch would give one tab and new panes where a drop of the same files gives tabs. Its M3
  checks pin the batch rule, the replaced-document Reopen entry, the map's "Discard and Open", and the refusal of a
  second replace while a question is up. These need amending before M3 is built, or 062 makes them dead code. Its M3
  also gains UTERM-075's opening kind on routed opens that add a tab, keyed on the terminal session for `uniterm open`
  and on the sending app for a Launch Services sender. Its M5's program file opens spend the same kind, keyed by
  source. Amended 2026-12-05; see Decision Log.
- UTERM-015 — "How a file type maps to an applet" and the drop rules: a viewer pane takes several dropped files. Its
  rule that a caller learns nothing about a user's file outside its read scope must hold per tab. See "Read scope
  applies to each tab".
- UTERM-040 — accepted, not started. It retires the map's command layers and moves program pins into the document under
  the document, in place at the map's schema 0.0. Which tab a program's pin edit lands in is a question either way.
  Amended 2026-11-27; see Decision Log.
- UTERM-042 — its tab action menu reaches viewer tabs. Its "Panes with no tab bar" rationale says drivers attach only to
  the image and map viewers, "which have one tab each", so a driver's chip shows at the pane level. That no longer holds.
  Its single close for a set of tabs asks one Close-or-Cancel question for the set. When the set holds a map tab with
  edits, that question must offer Save, Don't Save, and Cancel, per "The map's unsaved edits across tabs". M5 built that question
  for a set of tabs that holds map tabs with edits, through `askUnsaved`. Amended 2026-12-09; see Decision Log.
- UTERM-054, UTERM-055 — "For an applet with one tab or no per-tab owners, a pane among the program's targets counts as
  wholly its own", and a pane capture shows every title in the tab bar. Viewers now keep per-tab owners in group panes,
  so that rule needs amending: a driver's own pane counts as wholly its own, and a group pane's tab scope is the tabs
  the program owns. Its open question "What a program's capture shows of a file the program may not read" decides
  whether a capture shows the titles of tabs outside the program's scope. UTERM-054 settled it: a capture never shows a
  file the program may not read. The bug `20261122-capture-bypasses-image-viewer-read-scope` is fixed, and M1 extends
  that rule to the title of each tab. Amended 2026-12-09; see Decision Log.
- UTERM-041 — accepted, not started. It exempts a driver's pane from the per-tab authority marker because "Only the
  image and map viewers accept a driver ... and each has one tab", and says the exclusion "needs another look" if a
  multi-tab applet accepts a driver. It also puts the marker on a viewer's one tab. Both premises end here. Under "What
  a program may reach", a driver reaches every tab of its own pane, so its exemption can stand at the pane level, while
  group panes mark the tabs a program owns.
- UTERM-028, UTERM-056 — UTERM-063 holds every external wire at version 0, so this proposal changes those wires in
  place and waits on neither. UTERM-028 lands in place too, and UTERM-056 is deferred until ScriptWire's
  declaration.
- UTERM-006 — M5, exec driver reads, assumes one source per image pane.
- UTERM-061 — the viewers' tab commands join the titles shared across applet types.
- UTERM-070 — its aside loads for the user's open end at M2 to M5. Its aside loads for `send`, `show`, and
  `show-markdown` carry into named tabs. M2 replaces its paired leases.

## ADR Deviations

- ADR-15, no carve-out (run best guess): a program's `open` on a map pane that already shows a file was refused until
  the map viewer held several tabs, while the user's Open… replaced the document there. The work read `open` as
  matching the user's add-a-tab. That act had no user counterpart on a one-tab viewer, so under ADR-15's last bullet
  there was no user behavior to match. The deviation ended in M5, when the map's `open` began to add a tab beside the
  file like the user's open. The text viewer's deviation ended in M3, and the image viewer's in M4. No viewer carries it
  now. Amended 2026-12-09; see Decision Log.
- ADR-18 P1 and P4, `proposed` (run best guess): one unreadable tab entry in a saved data viewer, image viewer, or map
  viewer pane refuses the whole pane, and the restore does not skip the entry. The text viewer's pane does the same,
  so every tabbed viewer follows this reading. The work reads the pane as the entry that has a
  meaning of its own. Restoring the other tabs and writing the pane back would drop a file the user opened. Nothing is
  lost on disk, since a refused pane is written back as the layout held it. Amended 2026-12-09; see Decision Log.
- ADR-15, `proposed` (run best guess): a program's `send` fills a named tab in place and never selects it, in the data
  viewer, the text viewer, the image viewer, and the map viewer. The data viewer has no `open` for a program. The work reads ADR-15's
  last bullet so that the user has no replace inside a tab once the viewer holds tabs. The user's open adds a tab, and
  so a program's send into a tab matches no user behavior to copy. Amended 2026-12-09; see Decision Log.

## Summary

The data, text, image, and map viewers each hold several files as tabs in one pane. They draw the shared tab bar the
terminal and the browser use, which stays hidden while a pane has one tab. Every open the user makes into a viewer pane
adds a tab and selects it: the pane's Open…, Cmd-T, a drop, and a routed open that lands on the pane. A tab, once
loaded, stays loaded, as browser tabs do.

## Motivation

The user reviewed the data viewer on 2026-11-26. A pane holds one file, so keeping a second file open means a second
pane, and each extra file costs a split. The text, image, and map viewers have the same shape. Each publishes one tab
and draws no bar, and every way of opening a file replaces the one document. A drop of several files is refused in all
four.

Tabs let one pane switch between files. Comparing two files side by side still takes two panes.

The shared pieces already exist. The tab model, the tab bar, Close Tab or Pane, Reopen Closed Tab or Pane, the
palette's tab search, and script tab addressing all work on any applet that publishes tabs. The terminal and the
browser use them today.

## Design Decisions (Settled)

### All four viewers get tabs

Decision: the data, text, image, and map viewers each hold a list of tabs, one file per tab, and draw the shared tab
bar. The bar is hidden while the pane has one tab, as in the terminal and the browser. Closing a viewer's last tab
closes the pane, through the shared Close Tab or Pane rule.

Rationale: the user chose one proposal for all four viewers. They share one source contract and one problem.

### Every user open adds a tab

Decision: every open the user makes into a viewer pane adds a tab and selects it.

- The pane-local Open… adds a tab.
- Cmd-T opens the file panel, and the chosen file opens in a new tab.
- A drop adds a tab for each dropped file. A drop of several files is no longer refused.
- A routed open that lands on the pane adds a tab, once UTERM-018 routes opens to existing panes.
- A tab whose file fails to load shows its failure in that tab. No check runs before the tab opens, so every failure
  behaves one way.

Amended 2026-11-27; see Decision Log.

Rationale: the user chose it on 2026-11-26 over keeping replacement for some paths. What a program's open does is
settled separately. See "What a program's open does".

### A loaded tab stays loaded

Decision: a tab keeps its document once it has loaded, whether or not it is selected. A restored tab loads the first
time it is selected, as a restored browser tab does. Nothing evicts a hidden tab, with one exception for image
backdrops. See "What a hidden image tab keeps".

Rationale: the user chose this on 2026-11-26. No applet unloads hidden tabs. The user expects opening large files to use
a lot of memory.

### The data viewer's memory budget applies to each file

Decision: the data viewer's memory budget bounds each file on its own, not every pane and tab together. A single file
past the budget still stops at its first rows, with UTERM-009's notice. The memory-pressure warning still stops every
load running at that moment, in every tab.

Rationale: the user chose this on 2026-11-26. UTERM-009's shared budget was there so that "a huge file cannot get
uniterm killed along with its terminals". A shared pool also cuts later files short when several are open, and with
tabs that happens routinely. The user accepts the memory that many open files take. The app-wide guard is settled in
"An app-wide ceiling for data files".

### Read scope applies to each tab

Decision: wherever a program can learn about a viewer pane through events and replies, read scope is checked per tab,
not once per pane. That covers a tab's title in the pane listing, the pane's directory, a tab's content, and a pending
wait. A tab whose file is outside the caller's scope is listed with no title, as a pane is today. The pane-level title
and directory follow the selected tab's check.

Captures are not part of this decision. What a program's capture shows of a file it may not read is UTERM-054's open
question, and this proposal follows its answer for each tab.

Rationale: UTERM-015 settles that events and replies carry no path or content from a source outside the caller's read
scope. Today the check reads one path per pane, through the user-file source, and applies the answer to every tab's
title. With several tabs, a program scoped to one folder would read the names of files the user opened from another.
This restores UTERM-015's rule. It lands with the first milestone that publishes several tabs.

### What a program may reach in a viewer pane with tabs

Original question: a viewer pane may hold tabs the user opened beside tabs a program opened. Should a program reach
every tab in a pane it may control, or only the tabs it opened?

Decision: reach follows how the program came to the pane. (autonomous, addition)

- A driver attaches to a pane, not a tab, so under ADR-14 P2 its source is the whole pane. It reaches every tab of its
  own pane, as it reaches the pane's document today. Its own pane never checks tab owners, so its commands still run
  after Disconnect and after Revoke, as Revoke promises today.
- In a pane a program reaches as a member of its group, each tab has one owner: the run that opened it, or the user.
  The first tab of a pane a program opens is the program's from the moment the pane is created, whether it starts
  enabled or disconnected.
- Give Group, and UTERM-033's reclaim once it is built, give the new owner every tab the pane holds at that moment.
  Enable and Run hand over nothing.
- Owners survive a new control generation. The generation still voids queued work, so ADR-14 P11 holds. Owners clear
  when their grant ends.
- Tabs the user adds to a group pane stay the user's.

Rationale: a first draft of this decision recorded owners through the existing caller-owning contract, which clears
every owner on any control change. Enable, Disconnect, Revoke, and a driver's attach all change the generation. That
would refuse a deployed driver in its own pane after Disconnect or Revoke, refuse a script whose group pane was
disconnected and enabled again, and refuse a controller once the user ran a driver on its pane. All of those work
today, and the user uses Disconnect and Enable as a pause, so they must keep working. Making every widening a hand-over would sweep a tab the user dropped in to the program
at the next Enable. Reaching every tab would let a group's controller edit a map the user dropped into its pane: under
UTERM-040 a `remove`, or a `clear` with a prefix, which the user can undo. This rule keeps every caller that reaches a
viewer today, and keeps a user's later tab out of a group's reach, as UTERM-054 does for the terminal on Enable.

Leaves undone: Give Group hands over a viewer pane's tabs, while UTERM-054 gives a terminal or browser pane's existing
tabs to no one, and the terminal and the browser still clear their owners on any change of control. Aligning them is a
separate addition. A program that makes an empty group pane, where the user drops a file before the program shows anything, is
refused in that pane, where today it acts on the dropped file. It brings in per-tab owners in four viewers, an
owner-clearing rule beside the caller-owning contract, and an amendment to UTERM-054's capture wording so that a
driver's own pane counts as wholly its own.

### Tab identity

Original question: tab IDs are not saved, and a restored tab gets a new ID. Should tabs keep today's model, or get
stable IDs that are saved and never reused?

Decision: keep today's model, as the terminal and the browser use. (autonomous)

Rationale: script tab numbers are window-wide and never reused within a launch, and a stale number resolves to "the tab
is not open in that pane". No program holds a tab reference across a launch, since restore runs nothing under ADR-03
and no live binding is saved under ADR-14 P11 and P12. Saved IDs would change every tabbed applet's payload and two
outside wires with no caller to serve. Converged in 1 pass.

### An app-wide ceiling for data files

Original question: with a budget per file and no app bound, a drop of 20 large files can hold about 20 GiB in uniterm's
process. ADR-07 asks a design to say what bounds that exposure. Should an app-wide ceiling stay?

Decision: the memory-pressure guard becomes a state, not an event. The data viewer tracks the system's pressure level,
normal included. While the level is warning or critical, it refuses reservations past each lease's floor and stops
running loads. A lease's floor is still granted, so a small file still opens. Filters reserve nothing and still run. A
sort whose key memory would pass its lease's floor is refused while the level holds, with a notice that names memory
pressure, not the row count, and it runs once the level returns to normal. A load stopped this way resumes on its own
once the level returns to normal, and says so while it waits. A ceiling on the bytes all leases hold together joins the
guard as a backstop, sized against physical memory, for a machine whose pressure signal arrives late.
(autonomous, addition) Amended 2026-12-09; see Decision Log.

M2 measures without real pressure, as the user answered on 2026-12-09 ("Measure without real pressure"). It measures
each file's footprint against the bytes its lease was charged, tests the guard with an injected level, and builds the
physical-memory backstop. Whether the system delivers the return to normal, how long a warning lasts on a busy machine,
whether the warning arrives before swapping slows the terminals, and whether resumed loads bring the warning straight
back stay unobserved. They are a hand check left to the user.

Rationale: today a warning ends only the loads running at that moment, and a file opened while pressure persists loads
its full budget. So "the pressure stop is the only guard" names a weaker guard than it sounds. On traced facts, macOS
compresses and swaps memory rather than ending an app for its footprint, so the harm to guard against is a machine
slowed by swapping, terminals included. The system's own pressure signal tracks that harm across every process. A
fixed ceiling cannot see other apps' memory, so it cuts too early on a large Mac and too late on a busy one. Loading on
first selection bounds only how many files load at once. A helper would reopen the scope the user left out.

### Tab keys that collide with viewer keys

Original question: the terminal and the browser put Select Tab 1 to 9 on Cmd-1 to Cmd-9. The map holds Cmd-1 to Cmd-3
for its styles, and the image viewer holds Cmd-9 for Zoom to Fit. Which keys do the viewers' tab commands take?

Decision: every viewer declares all nine Select Tab commands. Only a colliding key is left off: the map's Select Tab 1
to 3, and the image viewer's Select Last Tab, exist in the menu and the palette with no key. The text and data viewers
take Cmd-1 to Cmd-9 in full. No collision warning posts. (autonomous)

Rationale: every key then behaves as it does today, or as the other tabbed applets' keys do, and every tab command
stays reachable. Preview also puts Zoom to Fit on Cmd-9, so moving the viewers' keys would break that convention and
the keys users of UTERM-006 and UTERM-008 have learned. Dropping numbered keys everywhere would take working keys from
the text and data viewers with nothing to justify it. A user's App Shortcuts remap still wins.

### What a program's open does

Original question: some program commands replace a viewer's document today: the text viewer's `show-markdown`, the
image viewer's `show`, and ScriptWire's `send`. Programs also open files through approved Launch Services senders and
`uniterm open`. Once the user's open adds a tab, what does a program's open do?

Decision: `show`, `show-markdown`, and `send` replace the content of the tab they name, and never the selected tab. A
new `open` command on the text, image, and map viewers adds a tab and selects it, as the user's open does. Each of
these answers with the identity of the tab it opened or filled, under ADR-16. Routed opens from `uniterm open` and
Launch Services senders keep making a new pane, as UTERM-015 says, until UTERM-018 routes them to an existing pane.
Then they add a tab under "Every user open adds a tab". (autonomous, addition)

Rationale: a live preview that calls `show-markdown` on every keystroke keeps one tab, since it replaces the tab it
names. Adding a tab per call would flood the pane. Once tabs exist, the user has no replace inside a tab, so a program's
replace has no user act to differ from, and the new `open` command matches the user's add under ADR-15. A routed open
makes a new pane today, so a tool that opens a file on every save already floods panes. A tab is milder. Every
external wire is at version 0 under UTERM-063, so these commands change meaning in place. See "Callers that cannot name a tab".
Leaves undone: the data viewer has no command schema, so no program command adds a data tab. A program fills one with
`send` into a tab it names. It brings in an `open` command in three viewer schemas.

**Decided by:** user, 2026-11-26

### What a program addresses in a viewer pane

Original question: script and controller commands name a pane and, optionally, a tab number. Only the browser reads the
tab today. What does a command with no tab act on once a viewer pane holds several tabs?

Decision: a program's command names the tab it acts on. uniterm never picks the target from the user's selection or
focus, and a command naming a tab outside the caller's tab scope is refused. The user chose this at the review gate, to
remove ambiguity. UTERM-064 holds the rule for every applet. Every caller names a tab, per "Callers that cannot name a
tab", and finds one to name per "Finding a tab to name".

Rationale: a command that names its target means one thing, whatever the user does meanwhile. Acting on the selected
tab would send a driver's `zoom` into a tab the user just switched to. Acting on the caller's last tab is hidden state
kept for each caller, which the project's instructions ask to avoid. ADR-16 records the principle.

### Callers that cannot name a tab

Original question: a driver or native controller built against today's versions cannot name a tab. Should it keep
acting on its own tab, as ADR-13 would require, or must every caller name a tab?

Decision: every caller names a tab, now. UTERM-063 resets every wire to version 0, which carries no compatibility
promise, so a program built against an earlier build is rebuilt against the current one. The user chose this at the
review gate.

Rationale: keeping a second rule for old callers would keep the hidden caller's-tab state this proposal removes, and
the version splits it needs.

### Finding a tab to name

Original question: a program needs a tab's identity before it can name it. How does a program that lost track, or
wants its own tab, find one?

Decision: settled for every applet in UTERM-064: commands take only an identity, a caller's own-tab alias and a find
query return identities, the pane listing shows each tab's owner, "not open" and "not yours" share one error, and
aliases follow one documented naming convention. This proposal's viewers follow it. The user chose this at the review
gate.

### The saved layout's tab list

Original question: none of the four viewers' payloads has a tab array. Bump each viewer's payload version, or write the
lowest version that holds what the pane has?

Decision: add the tab array as a new field, and write the lowest version that holds what the pane has, as the text
viewer's payload does. A one-tab pane still saves in today's format. A payload at the newer version holds the tab array
and no flat fields beside it. A data viewer's payload also holds the selected tab's index, as the browser's does.
(autonomous) Amended 2026-12-09; see Decision Log.

Rationale: both are lossless under ADR-06, and only this one keeps one-tab panes live when the user goes back to an older
build. Under a bump, every viewer pane becomes a placeholder there. The text viewer and UTERM-040 already follow this
rule. A newer build reads version 1 as one tab. An older build keeps a multi-tab pane's bytes and writes them back
unchanged. No deploy order is needed. Converged in 1 pass.

### A new pane's empty tab

Original question: a tab list is never empty, and a new viewer pane shows one tab that offers Open and a drop. Read
literally, every user open adds a tab beside it. Should that empty tab stay, or be filled? And which tab does a drop of
several files select?

Decision: a pane that holds no file shows one placeholder tab, and the placeholder exists only while the pane holds no
file. The first open removes it and adds the file's tab, with a new tab ID owned by whoever opened it. A map placeholder
that holds pins is a document, not a placeholder, and is never filled or removed this way. A drop of several files
selects the last dropped file's tab. (autonomous)

Rationale: every viewer's routed and launcher pane is built empty and then opened into, so a literal "adds a tab" would
give every new viewer pane a tab bar with an empty tab, not only a drop on a new pane. One rule covers the factories,
drops, Open…, and program opens. Filling the placeholder in place would keep its ID and its owner, so a user's file
dropped on a program-made pane would become the program's tab. A new ID owned by the opener keeps "What a program may
reach" whole. Selecting the last dropped file's tab is what "adds a tab and selects it" does applied once per file.
Converged in 1 pass.

### What Cmd-T means to a program

Original question: a script's tab open dispatches on the shared tab-opening contract and expects a tab back at once. A
viewer's Cmd-T shows a file panel, which cannot answer at once. Should viewers adopt the contract, or refuse?

Decision: viewers do not adopt the tab-opening contract. A program's tab open on a viewer pane is refused with a message
that says the viewer opens tabs from files. On the text, image, and map viewers it names the `open` command. On the data
viewer, which has no command schema, it says a program can replace its tab with `send`. The refusal comes from its own
hook, not from a stub of the tab-opening contract, and the host never switches on applet type to find it. (autonomous)

Rationale: nothing changes for existing callers, and the message points to the real path. Adopting the contract would
make an empty tab no user can make, which ADR-15 asks a program-only capability to avoid, and it would duplicate the
`open` command. Raising a file panel for a program would bring in a program-raised modal and a handle reply no caller
needs. Converged in 1 pass.

### The map's unsaved edits across tabs

Original question: the map asks Save, Don't Save, or Cancel when a close would lose edits, and an applet reports one
unsaved-work label. How does a close ask about several map tabs with edits?

Decision: an applet reports unsaved work per tab, as it already reports running work per tab. Each close act asks one
question that lists every tab with edits it would close: Close Tab, a pane close, a window close, quit, and UTERM-042's
set closes, such as Close Other Tabs. Save then saves each listed tab in turn. A Cancel partway through Save leaves the
earlier tabs saved and the close cancelled, as a window close does today. (autonomous)

Rationale: window close and quit already ask one question that lists every pane, and the running-work report is
already per tab. UTERM-042 settled one question for a set of tabs, since asking once per tab needs a sequence and a rule
for a refusal halfway. Asking each tab in turn would contradict both. Converged in 1 pass.

### Opening a file a tab already shows

Original question: when the user or a program opens a file that a tab in the pane already shows, should it add another
tab, or select the existing one?

Decision: it adds another tab, as the browser does for a second visit to an address. (autonomous)

Rationale: this is the plain behavior, with no rule for the case. Reopening still refreshes a data file, which has no
watcher and no Reload today. Selecting the existing tab would hand a program's `open` a user-owned tab as its caller's
tab, so its later commands would land in the user's tab, and it would leave a changed data file stale. Two tabs editing
one map file are caught at save by the map's existing conflict check. Converged in 1 pass.

### What a hidden image tab keeps

Original question: the image viewer's bitmap budget is one lease per pane, with one floor. Should hidden image tabs keep
their bitmaps in the pane's lease, get a lease each, or release their bitmaps?

Decision: a hidden image tab keeps what the image viewer's off-screen code keeps today: its fit backdrop and the frame on
screen. It releases its tiles, zoomed frames, the helper's level, and its cached neighbors, through that same code. All
of a pane's tabs share its one lease. When a reservation for on-screen content would fail, hidden tabs' backdrops give
way first, least recently selected first, in any pane's lease. On-screen content is never refused while a hidden tab
anywhere holds a backdrop. (autonomous) Amended 2026-11-27; see Decision Log.

Rationale: the viewer's off-screen code already keeps only the backdrop, so a hidden tab reuses it, and switching to
it is instant at fit. Keeping everything in the shared lease would hold tiles nobody sees, and today's reservation frees
only the current image's cache, so the selected tab could be refused its first frame. A lease per tab grants a floor to
content nobody sees. Releasing every bitmap would stall a program's `wait` on its hidden tab, and turn a tab whose
folder image was deleted into an error. Without reclaim across panes, one pane's hidden backdrops could starve another
pane's zoom. Converged in 1 pass.

### A hidden tab's running work

Original question: the image viewer's slideshow, animated images, and prefetch run in its pane, and a detached pane
pauses them. What does a hidden tab do?

Decision: a tab runs perceptible work only while it is on screen, meaning the tab is selected. A hidden tab pauses its
animation, its slideshow timer, keeping the intent to play, its prefetch, and its tiles, and resumes when selected. Its
alerts go out at once and name its file, as the terminal's hidden tabs do. It still asks the helper for the still
decodes its own first load and its program's commands need, behind the selected tab's requests, until a request has been
passed over 8 times. It then goes next. A program's zoom into a hidden tab settles without waiting for tiles.
(autonomous) Amended 2026-12-09; see Decision Log.

Rationale: a hidden tab is not seen, so its animation and slideshow would run for nobody. Keeping a slideshow
running would also make the pane's one helper serve the hidden tab, starving the selected tab's tiles and frames. Holding
alerts back would hide a failed open until the user selects its tab, against M1's notice rule. Pausing still decodes
would stall a program's `show` and `wait` on its hidden tab. The off-screen code's zoom wait had the same gap, filed
and since fixed as `20261126-detached-image-zoom-wait-never-settles`. Without the bound of 8, a selected animation or a
run of tiles keeps the helper's one queue busy, and a hidden tab's `show` fails with its time bound before the queue
reaches it. Converged in 1 pass.

## Design Decisions (Open)

None. Every question is settled.

## Risks

- **A program learns the names of files outside its read scope** — likelihood: high, impact: high.
  Without per-tab checks, the pane listing and the pane's directory leak tab titles from the moment a pane holds several
  tabs.
  Mitigation: "Read scope applies to each tab" is settled, and M1 builds it before any viewer publishes several tabs.
  Captures follow UTERM-054's answer.
- **Program commands meet several tabs before their rules exist** — likelihood: medium, impact: medium.
  Mitigation: M1 settles and builds the program-facing rules before any viewer milestone ships tabs.
- **Many large data files slow the machine** — likelihood: medium, impact: medium.
  macOS compresses and swaps memory rather than ending an app for its footprint, so the harm is swapping that slows
  every process, terminals included. Nothing already loaded is freed.
  Mitigation: the memory-pressure guard holds as a state, so no file loads past its floor while the system reports
  pressure. A physical-memory backstop bounds the bytes all files hold when the warning arrives late. Whether the
  warning arrives in time is not measured under real pressure, and is a hand check left to the user. Amended 2026-12-09;
  see Decision Log.
- **UTERM-018 M3 is built on the replace model first** — likelihood: medium, impact: medium.
  Mitigation: amend UTERM-018's batch rule and M3 checks when this proposal is accepted, before M3 is scheduled. The
  same holds for UTERM-041's driver-pane exemption, UTERM-042's set close, and UTERM-054 and UTERM-055's tab-scope rule
  for applets with one tab.
- **Programs built against an earlier build stop working** — likelihood: high, impact: low.
  Every program command to a viewer must now name a tab, and the replace commands answer with an identity. A driver or
  native controller written for today's wires fails until it is rewritten. Accepted: every external wire is at
  version 0 under UTERM-063, which makes no compatibility promise, and the only such programs are the user's own. The user chose this at
  the review gate.
- **Program-opened text and map tabs have no memory bound** — likelihood: low, impact: medium.
  A loaded tab stays loaded, and each keeps its own web view or map view. A source at the opening budget accumulates
  them, and ADR-07 asks the design to say what bounds that. Accepted: UTERM-075's opening kind limits how fast a source
  adds them, covering the viewer `open`, revoking the run ends its reach, and the user closes tabs as with any tabs
  they keep. Per-view cost is not measured. (autonomous) Amended 2026-12-05; see Decision Log.
- **UTERM-006 M5 is built on one source per image pane** — likelihood: medium, impact: low.
  Mitigation: amend UTERM-006 M5's driver reads to name a tab when this proposal is accepted, before M5 is scheduled.
- **The payload change strands a newer layout on an older build** — likelihood: medium, impact: low.
  Mitigation: ADR-06 keeps an unreadable payload's bytes and restores the pane as a placeholder. One-tab panes still save
  at today's version, so older builds read them.
- **A map tab's edits are lost on close** — likelihood: low, impact: high.
  Mitigation: every close path asks about each tab with edits. M5 checks Close Tab, pane close, window close, and quit.

## Milestones

### M1: Shared tab groundwork and the program boundary

**Status:** DONE

Amended 2026-12-09; see Decision Log.

- Read scope is checked per tab for titles, content, and pending waits. A program scoped to one folder never reads the
  title of a tab whose file is elsewhere. The pane-level title and directory follow the selected tab's check
- A pending wait checks the source of the tab its handle belongs to, not the selected tab
- The shared add path takes each open as its own tab: N rapid opens, or N dropped files, add N tabs in order, and
  none supersedes another. No viewer holds several tabs yet, so M1 builds it as a shared piece and proves it on a
  multi-tab fixture, and each viewer's milestone adopts it
- Each tab keeps its own notices. A hidden tab's load notice names its file, and a new tab's load never drops another
  tab's notices. M1 builds the shared record and proves it on the same fixture, and each viewer's milestone adopts it
- Each viewer records each tab's owner in group panes. Give Group and reclaim give the new owner every tab the pane holds
  at that moment, Enable and Run hand over nothing, and tabs the user adds later stay the user's
- A program-opened pane's first tab is the program's from creation, whether the pane starts enabled or disconnected
- Owners survive a new control generation, and clear when their grant ends. The caller-owning contract's rule that
  owners end with any change of control is amended for viewers, or viewers use a contract of their own
- A driver's commands to its own pane run after Disconnect and after Revoke, and reach every tab of that pane. They are
  marked as the driver's explicitly, never by leaving the caller out
- Every program command to a viewer names its tab, as UTERM-064 requires
- `show`, `show-markdown`, and `send` replace the named tab, never the selected tab, and a replace into a hidden tab does
  not select it. `send` carries the caller's grant and passes the named tab through
- The new `open` command on the text, image, and map viewers reads a file in the caller's read scope into a pane that
  shows no file. The placeholder tab gives way to a new tab owned by the opener. On a pane that already shows a file,
  `open` is refused with a message, and never replaces the document. Adding a tab beside an existing one lands with the
  viewer's own milestone
- The viewers' `open`, `show`, `show-markdown`, and `send` answer with the identity of the tab they opened or filled, and
  a viewer's events carry their tab's identity
- UTERM-064's find query and pane listing see viewer tabs and their owners
- A tab brought back by Reopen Closed Tab is the user's, whoever owned it before. M1 builds the owner record's forget
  step and proves it on the fixture, and each viewer's milestone calls it when it adds tab close and reopen
- A capture draws a blank title for each tab whose file the caller may not read, and is not refused for it. Each
  viewer's capture renders through the shared wrapper, and the wrapper blanks the titles in the tab bar the viewer
  returns. A viewer draws a tab bar only from its own milestone, so M1 proves the path on the fixture's real capture
- The viewer `open` spends UTERM-075's opening kind, keyed by source, and an `open` past it is refused as
  `rate-limited`. A driver's open in its own pane keys on its run, so a revoked driver whose commands still run keeps
  its bound. The user's own opens are never limited. Amended 2026-12-05; see Decision Log.
- Sent files are kept per tab, and a file is released when its tab closes, so a second send never deletes a file an
  open tab reads. A tab's earlier sent file stays on disk while the tab can still go back to it, and closing the tab
  removes every sent file it held, by UTERM-070's rule
- A viewer that has no tabs yet still keeps its file when a chosen open fails its load, as UTERM-070 builds
- A program's tab open on a viewer pane is refused through its own hook, with a message that names `open`, or `send`
  for the data viewer
- A pane's placeholder tab exists only while it holds no file. The first open removes it and adds a tab with a new ID
  owned by the opener, and a map placeholder that holds pins is never removed this way

**As built:**

The viewers share one owner contract, `ViewerTabOwning`, built on `TabOwning` for the host's tab scope. It is not the
caller-owning contract, whose owners end with any change of control. Terminal and browser keep that one. A viewer's
first tab is owned from creation, and Give Group and reclaim hand over the tabs a pane holds. Enable and Run hand over
nothing. See the Decision Log for the choice.

A viewer's command names its tab through `TabAddressing`, and `send` no longer falls back to the selected tab. A program's
tab open on a viewer is refused through `TabOpenRefusing`. The text, image, and map viewers answer `open` with the new
tab's identity, and the image and map events carry a tab. Exec drivers name a tab with `tab-id`. Sent files are kept
per tab in the script host, and the fake window layer in its tests names tabs.

When M1 was built, no viewer used the multi-tab pieces yet. They are `SourceAdds`, `TabAdding`, `TabNotices`, and the
owner record's prune on every tab report. A fixture viewer with several tabs, built on the tab store and its drained
reports, proves each. The capture wrapper is called by all four viewers' captures, and it blanks titles once a viewer
returns its tab bar. The fixture's capture runs that production path and proves it. The defaults that assume one tab,
the file a tab shows and a send into a tab, now fail closed for an applet with several tabs and log the miss. M2 to M5
then adopted the pieces, so all four viewers use them now. M3 to M5 added `open` beside an existing file.

M1 left the send path's cancel of a user's waiting swap in place, because a viewer still replaced on a user open then.
No viewer replaces on a user open now, so that cancel no longer runs for any of them. Amended 2026-12-09; see Decision
Log.

Found and fixed: the text viewer's remote schema listed no `open`, which the window tests caught. Nothing else beyond
the checks.

### M2: Data viewer tabs

**Status:** DONE

Amended 2026-12-09; see Decision Log.

- A data viewer pane holds several files as tabs, draws the shared tab bar, and hides it with one tab
- The viewer adopts M1's shared pieces: the ordered add, the per-tab notices, its tab bar returned for capture title
  blanking, and the owner record's prune on every tab report. It overrides the per-tab file and the send into a tab. A
  send into a data tab no longer cancels a user's waiting swap. The shared cancel stays for the viewers that still swap
- The pane-local Open…, Cmd-T, and a drop each add a tab and select it. The "Drop one file at a time" refusal is gone,
  and a drop of several files adds one tab per file and selects the last dropped file's tab. A new pane holds no empty
  tab beside its first file
- Opening a file a tab already shows adds another tab, and the new tab reads the file as it is now
- Next, previous, and numbered tab selection work as "Tab keys that collide" settles. Close Tab or Pane closes the
  selected tab, and the last tab's close closes the pane
- Reopen Closed Tab or Pane brings back a closed data tab with its sort and filter
- A hidden tab keeps its rows. A restored tab loads when first selected
- A restored tab that was never selected saves its path, bookmark, sort, filter, and sheet unchanged
- Each file has its own budget. While the system reports memory pressure, reservations past each lease's floor are
  refused and running loads stop in every tab, and loads go on normally once it reports normal
- Loading several dropped files never blocks the main thread
- Each tab keeps its own find, filter, and popovers
- The pane-local Open and a drop add a tab, and this viewer's aside load and supersede rule for the user's open from
  UTERM-070 are removed
- `send` into a named tab loads aside, and a failed load keeps that tab's content, as UTERM-070 builds
- The budget for each file replaces UTERM-070's paired leases
- Relaunch restores every tab and the selected tab. A one-tab pane saves at today's payload version, and a payload at
  the newer version holds the tab array and the selected tab's index
- The memory-pressure guard holds as a state, and a physical-memory backstop bounds the bytes all files hold. Its first
  check measures each file's footprint against the bytes its lease was charged, and tests the guard, the fallback, and
  the backstop with an injected level. It does not measure real pressure, as the user answered on 2026-12-09
  ("Measure without real pressure"). The footprint numbers are recorded in the As built block. Whether the system
  reports the return to normal, how long a warning lasts, whether the warning arrives before swapping slows the
  terminals, and whether resumed loads bring the warning straight back stay a hand check left to the user
- A load stopped by memory pressure says so, and resumes on its own once the level returns to normal. A lease's floor
  is granted under pressure. Filters run under pressure. A sort past its floor is refused with a notice that names
  memory pressure, not the row count, and runs once the level is normal
- Under the state guard and under its fallback alike, a tab loaded before a warning sorts again, as
  `20261126-memory-warning-stops-sorting-in-open-data-panes` fixed for one file. Amended 2026-12-09; see Decision Log

**As built:**

A data viewer pane holds a tab for each file. Each tab owns its table, view, aside, popovers, and kept saved record. The
pane draws the shared tab bar, which shows from two tabs. A user open, the pane's Open button, Cmd-T, and a drop add
tabs through `SourceAdds`, in order. A drop of several files adds one tab per file and selects the last. A pane that
holds no file replaces its placeholder with the first file. The pane's picker no longer swaps the file under the
current tab. The send path no longer cancels a user's waiting swap for a data viewer.

Close, reopen, and selection work through the shared tab keys. Closing the last tab closes the pane. A closed tab keeps
its sort and filter, and the pane keeps the last 20. A tab reads its file when first selected, so a restored pane loads
only the selected tab. Each tab keeps its own notices, so a hidden tab's notice names its file. The owner record and the
read scope work for each tab, and `send` names its tab.

The saved form is version 1 for one tab and version 2 for several. Version 2 holds the tab array and the selected
tab's index. One bad entry, an empty list, or a selection out of range makes the payload corrupt. A newer version is
refused with its number. Each tab keeps its encoded record, and the pane moves its saved-state revision before each
report, so a report that changes nothing builds no payload.

The budget is per file. `TableBudget` charges each lease against its own limit, and a shared ceiling of half of
physical memory bounds the bytes all leases hold. The memory-pressure state holds under the state guard. Reservations
past a lease's floor are refused, running loads stop, and the loads resume when the level returns to normal. Under the
event fallback only the loads running at the warning end. A sort past its floor is refused with a notice that names
memory pressure. A load that reaches the ceiling ends with its rows and a notice, and does not resume on its own. A gate
starts at most four loads at once, the selected tab's first, so dropped files never block the main thread. A session
starts unselected, and the pane sets its flag where it makes a session and as the selection moves. A reopened tab reads
with the user origin. A send into a named tab starts that tab's record in the tab's own folder.

`make data-footprint` measured the process footprint a loaded file adds against the bytes its lease was charged. The
table is in the Decision Log. The footprint exceeds the charge by 4 to 6 percent for files of 8 and 32 MiB, and falls
to 0.77 to 0.79 of it for files of 128 and 512 MiB. So the charge undercounts small files slightly. The ceiling of half
of physical memory in charge then bounds small files at about 0.53 of physical memory in footprint, plus the process
baseline. It bounds large files lower.

Real memory pressure was not measured, as the user answered on 2026-12-09. The injected level proves the state guard,
the fallback, and the backstop. Whether the system reports the return to normal, how long a warning lasts, whether the
warning arrives before swapping slows the terminals, and whether resumed loads bring the warning straight back stay a
hand check left to the user.

Tests: the package tests for the tabs, the saved forms, the budget, the pressure paths, and the footprint gate. The UI
tests for the tab bar run in light and dark, and the screenshots stay out of the repository.

Found and fixed: a pane restored with several tabs drew no tab bar until its first change. It now shows the bar on
restore, and a test pins it.

### M3: Text viewer tabs

**Status:** DONE

Amended 2026-12-09; see Decision Log.

- A text viewer pane holds several documents as tabs, with the same open, select, close, and reopen behavior as M2
- The viewer adopts M1's shared pieces: the ordered add, the per-tab notices, its tab bar returned for capture title
  blanking, and the owner record's prune on every tab report. It overrides the per-tab file and the send into a tab.
  Its send path no longer cancels a user's waiting swap
- `open` on a pane that already shows a file adds a tab beside it, owned by the opener, and selects it
- Each tab keeps its own scroll position, find, and contents sidebar state
- A decoder helper exit shows a failure in the tab it was serving. The other tabs decode again on their next request
- Each tab keeps its own web view, and a web content process that ends reports to its own tab
- A hidden tab's alerts go out at once and name its file. A hidden tab holds its content changes through the text
  viewer's existing held change, and applies them when selected. A deleted file is not held: its notice and its
  segment apply at once
- The pane-local Open and a drop add a tab, and this viewer's aside load and supersede rule for the user's open from
  UTERM-070 are removed
- `send` and `show-markdown` into a named tab load aside, and a failure keeps that tab's content
- Relaunch restores every tab and the selected tab. A one-tab pane writes the tab's own version, 1 or 2. A pane of
  several tabs writes version 3, which holds the tab list and the selected tab's index
- A handle belongs to its tab. Each tab has its own load slot and at most 32 handles, a tab's load end settles only its
  own handles, and a `wait` that names one tab with another tab's handle is refused as not found
- A Markdown render in a hidden tab finishes. The tab's page renders parked in the window, under the body, with no
  drawing, no hit, no keys, and no accessibility element, and returns to its tab when it settles
- A controller's keys reach the text viewer's shown tab only when the controller reaches that tab. A tab another
  program owns gives it no key. Amended 2026-12-09; see Decision Log

**As built:**

The text viewer is a pane of tabs. `TextViewerApplet` holds the tab list, the shared container and tab bar, the owner
record, the closed tabs, and the saved-state revision. Each `TextTab` owns its document, view, web view, file watch,
helper client slot, loads, notices, find, sidebar, and kept saved record. A user open, the pane's Open button, Cmd-T,
and a drop add tabs through `SourceAdds`, in order, and select the last. A program's `open` adds a tab beside the file,
owned by the opener, and selects it. A pane that shows no file gives its placeholder to the first file, with a new ID.

The remote handle table has a load slot for each tab, so one tab's load end never settles another tab's handle. The
reads of the viewer, the listing, find, capture title blanking, and a wait are all judged by the tab's own file. A
`wait` that names a tab and holds another tab's handle is refused as not found in both directions. A tab capture of a
tab outside the caller's read scope is refused.

Reports go by tab ID through the store, and the pane drains each one right before it tells the host. Only a change of
authority reports the whole list. A restored pane loads its selected tab only. An unselected restored tab builds no
view, watch, helper, or web view, and it saves back its tree unchanged, unknown fields included. The saved-state
revision moves before each report that follows a saved change, and a check builds nothing.

A hidden tab that renders Markdown settles. Its page is parked in the pane's parking layer in standby, and a test pins
the parked state at the moment it exists: one page parked, drawing nothing, taking no hit or key, and back in its tab
when the render ends. A tab is off screen when it is not the selected one, so a restored tab nobody selected parks its
render too, and a test pins that. The tests do not pin that a render without the park never finishes, since WebKit's
throttling is not a state a test can force. `TextTab.untilSettled()` is the per-tab signal the tests wait on. A program's
`scroll` and `find` on a hidden, rendered Markdown tab end with their handles done, and a test pins that.

The window's key route judges the shown tab against the key owner for a pane that holds several tabs. A pane with one
tab behaves as it did before tabs, so a driver anchored to a one-tab member of a connection's group keeps its keys when
the connection owns that tab. At most 4 decoder helpers run at once across the pane's tabs. A program's aside decode of
a helper-decoded file waits on the same gate as the tab's own decode, and a test pins that.

The map viewer kept the empty-pane rule for `open` until M5, and a test pinned the text of its schema and refusal. The
image viewer kept it until M4. Docs, the presenter example and its pinned test, and the tab keys' menu check follow. The UI tests attach the tab bar in
light and dark and add a tab from the bar's New Tab, and no screenshot is committed.

The guesses, the amendments, and the prior text of each are in the Decision Log under the M3 entry. A program's send
into an unread restored tab drops the tab's saved read only when the send commits. A send that fails keeps the saved
read, so the first selection shows the saved file. Nothing else beyond the checks.

### M4: Image viewer tabs

**Status:** DONE

Amended 2026-12-09; see Decision Log.

- An image viewer pane holds several images or folders as tabs, with the same open, select, close, and reopen behavior
  as M2
- The viewer adopts M1's shared pieces: the ordered add, the naming rule for a hidden tab's notices, its tab bar
  returned for capture title blanking, and the owner record's prune on every tab report. It overrides the per-tab file
  and the send into a tab. Its send path no longer cancels a user's waiting swap
- `open` on a pane that already shows an image adds a tab beside it, owned by the opener, and selects it. The file loads
  in that tab as its own first load, through the descriptor the host opened. A file that fails shows its reason in the
  tab, and no empty tab stays
- Each tab keeps its own zoom and position while it lives, and its folder place in its saved record. A restored or
  reopened tab comes back at fit
- A hidden tab keeps its fit backdrop and the frame on screen, and releases its tiles, zoomed frames, the helper's
  level, and its cached neighbors through the viewer's off-screen code, which M4 extends to drop the cached neighbors
  and the fit frames beyond the one on screen
- On-screen content in any pane takes back hidden tabs' backdrops, least recently selected first, before it is refused.
  The budget's count follows what views actually hold
- Every gate on running work tests "on screen", which means selected. A hidden tab's animation, slideshow timer,
  prefetch, and tiles pause and resume on selection
- A hidden tab's alerts go out at once and name its file. Its still decodes for its first load and its program's
  commands run behind the selected tab's requests, until a request has been passed over 8 times. A program's zoom into a
  hidden tab settles without tiles
- A tab that loads while hidden decodes at the pane's size and scale, and registers its backdrop for reclaim at once. A
  hidden tab's load never reclaims another hidden tab's backdrop
- A request for a source the helper dropped ends as a lost source, never as a refusal. The tab opens it again without a
  visible error, and selecting a tab whose source was dropped does the same
- A decode helper crash shows a failure in the tab whose first load, still, or program command was in flight. A lost
  prefetch stays quiet, as before, and only a prefetch decode already in flight when its tab was hidden can be lost.
  The other tabs keep their images and open their source again on their next request
- The pane-local Open and a drop add a tab, and this viewer's aside load and supersede rule for the user's open from
  UTERM-070 are removed
- `send` and `show` into a named tab load aside, and a failure keeps that tab's content
- Relaunch restores every tab and the selected tab. A one-tab pane writes version 1, and several tabs write version 2,
  which holds the tab list and the selected tab's index

**As built:**

The image viewer is a pane of tabs. `ImageViewerApplet` holds the tab list, the shared container and tab bar, the owner
record, the closed tabs, and the saved-state revision. Each `ImageTab` owns its record, listing, view with its zoom and
position, backdrop, cache, tiles, animation, slideshow, prefetch, aside, and handles. A user open, the pane's Open
button, Cmd-T, and a drop add tabs through `SourceAdds`, in order, and select the last. A program's `open` adds a tab
beside the image, owned by the opener, and selects it. A pane that shows no image gives its placeholder to the first
one, with a new ID. The tab commands take the shared keys. Select Last Tab leaves Cmd-9 to Zoom to Fit, and the palette
lists it, as "Tab keys that collide with viewer keys" says.

One decode helper serves the pane. `ImageHelperConnection` owns the process, its liveness, the source mirror, and the
one request in flight, and each tab holds an `ImageHelperClient` view of it. A pane queue holds one waiting request for
each tab, serves the selected tab first, and serves a hidden tab's request once it has been passed over 8 times. An open
from a hidden tab waits until no other tab has an open or a first still outstanding. The mirror records a source only
while the helper's recent list still holds it, and a tab that finds its source gone opens it again without a visible
error. A helper that ends tells the tab that owned the lost request, and tells every other tab quietly. `HelperClientTests`
and `HelperSandboxTests` pass unchanged.

The budget has one lease for the pane. The pane makes it and gives it to each tab, and the pane's close releases it. A
tab is on a registry that all panes share exactly while it is off screen and holds a backdrop, so a tab that loads while
hidden is on it too. The registry is stamped when the tab was last selected. A reservation for on-screen content takes
the oldest hidden backdrop back, in any pane, before it is refused. A reservation from a hidden tab never takes one. A
reclaimed tab drops every reference to its bitmap, shows "Opening…", and loads again when selected. A tab that leaves the
screen keeps only its backdrop, and gives back its cache, its prefetch, and every frame but the one on screen. A tab that
loads while hidden is sized and scaled from the pane, so it decodes at what it will show. After each step the bytes the
lease holds equal the sum of what the tabs hold, and a test sums them.

A program's `open` loads through the descriptor the host opened as the tab's own first load. A request for a source the
helper dropped ends as a lost source, and an aside or a promoted prefetch that meets it opens its source again. An aside
load's own timer runs twice the bound and starts when its decode reaches the helper. The timer and the helper's time
bound can end a slow aside in either order. A helper end that names an aside the timer already ended opens the shown
source again, as the other order does, so the image stays and no problem shows. A restored tab nobody selected shows its
file's name from its saved path, and a reclaim flag clears when a load resets the tab, so a load into a reclaimed hidden
tab is not decoded a second time on selection. The tab settles quiet when it has no load, request, prefetch, or folder
scan, and the tests wait on that.

Handles carry their tab. Each tab has its own table and at most 32 handles, a tab's load end settles only its own, and a
`wait` that names one tab with another tab's handle is refused as not found. The saved form is version 1 for one tab,
the tab's own record, and version 2 for several. One bad entry, an empty list, or a selection out of range refuses the
pane. A newer version is refused with its number. Reports go by tab ID through the store and the pane drains each one
right before it tells the host. A restored tab that was never selected opens nothing in the helper and saves back its
tree unchanged. The UI tests attach the tab bar in light and dark, and no screenshot is committed.

The user's Open, a drop, and `send` no longer cancel a waiting swap. Save As, a metadata panel, and drag-out do not exist
in the image viewer, so M4 builds none. The guesses, the amendments, and the prior text of each are in the Decision Log
under the M4 entry.

Found and fixed: a tab that held nothing but a load in flight counted as a placeholder, so an add replaced it. A test
pins that.

### M5: Map viewer tabs

**Status:** DONE

Amended 2026-12-09; see Decision Log.

- A map viewer pane holds several map files as tabs, with the same open, select, close, and reopen behavior as M2
- The viewer adopts M1's shared pieces: the ordered add, the per-tab notices, its tab bar returned for capture title
  blanking, and the owner record's prune on every tab report. It overrides the per-tab file and the send into a tab.
  Its send path no longer cancels a user's waiting swap
- `open` on a pane that already shows a map adds a tab beside it, owned by the opener, and selects it
- Each tab keeps its own region, style, and pins, including what UTERM-040 leaves of program pins
- Unsaved work is reported per tab. Close Tab, a pane close, a window close, quit, and UTERM-042's set closes each ask
  one Save, Don't Save, or Cancel question listing every tab with edits it would close
- Each Save As panel names the file of the tab it saves. A Cancel partway through leaves earlier tabs saved and the
  close cancelled. The question is a new host call, `askUnsaved`, that answers save, discard, or cancel
- Each tab keeps its own map view and undo history, so Undo in one tab never undoes another tab's edit
- A hidden tab's alerts go out at once and name its file
- A map tab closed with Don't Save and reopened behaves as a closed pane's undo does today
- The pane-local Open and a drop add a tab, and this viewer's aside load and supersede rule for the user's open from
  UTERM-070 are removed
- `send` into a named tab loads aside, and a failed load keeps that tab's content, as UTERM-070 builds
- Relaunch restores every tab and the selected tab, and restoring runs no program, per ADR-03

**As built:**

The map viewer is a pane of tabs. `MapViewerApplet` is the pane and keeps its public name. It holds the tab list, the
shared container and tab bar, the owner record, the closed tabs, the authority, the events, the saved-state revision,
and every report to the host. `MapTab` owns one file's record, document, pins, undo manager, region, style, load, save,
and its MapKit view. A user open, the pane's Open, Cmd-T, and a drop add tabs through `SourceAdds`, in order, and
select the last. A pane that holds no file and no edit gives its placeholder to the first file. A program's `open` adds
a tab beside the file, owned by the opener, and selects it. The tab commands take the shared keys. Cmd-1 to Cmd-3 stay
the map styles, so Select Tab 1 to 3 have no key and the palette lists them.

A tab builds its map view the first time it is on screen, and a restored tab nobody selected builds none and saves its
record back unchanged. The off-screen flag is derived from the selection and the pane's view. At most 4 tabs read a
file at once, through the new `ViewerLoadGate`, the selected tab's first. The text viewer uses the same gate now. A hidden
tab's place naming waits until it is selected. Each tab has its own undo manager.

Unsaved work is reported per tab. `Applet.unsavedWork` is a list of entries that each name a tab. Close Tab, a close of
a set of tabs, a pane close, a window close, and quit each ask one question that lists every tab with edits. The
question goes through the new `applet(_:askUnsaved:lifetime:)` host call, which answers save, discard, or cancel and ends
as cancel with its lifetime. Save writes each listed tab in turn, and a Cancel partway leaves the earlier tabs saved
and the close cancelled. Don't Save closes the tab and keeps its pins in the closed record, so Reopen brings them back,
as a closed pane's undo does. A tab reopened with such pins counts as unsaved work until it is saved.

The saved form is version 1, the tab's own record, for one tab, and version 2 for several, which holds the tab list and
the selected index. One bad entry, an empty list, or a selection out of range refuses the pane. A newer version is
refused with its number. The undo-only part holds the closed tabs and the unsaved pins of each tab by position, and the
layout file never holds it. The old flat undo-only form is still read for a one-tab pane.

The pin list's shown or hidden state belongs to the pane and is not saved. A tab the user adds or selects follows it.
This differs from the text viewer, where a new tab's sidebar starts hidden. A save reads a reopened tab's file with the
user origin.

A hidden tab's alerts and notices name its file. A capture draws the pane's tab bar with the titles of tabs the caller
may not read blanked. `send` into a named tab loads aside and keeps the tab's pins when the file fails. The UI tests attach the tab bar in light and dark, and no
screenshot is committed.

The pane-local Open and a drop no longer use the aside load or the supersede rule. A drop of several files adds a tab
for each, where it was refused with a warning before. The guesses, the amendments, and the prior text of each are in the
Decision Log under the M5 entry.

### M6: The user's check

**Status:** DONE

- The user opens, switches, closes, and reopens tabs in each of the four viewers in the running app, and confirms the
  tab bar reads well in light and dark

**As built:**

The user ran the check on 2026-12-11 and reported "Looks good to me in 4 viewers in all 5 steps." The steps were
open, switch, close, reopen, and a look at the tab bar in light and dark.

## Decision Log

- 2026-11-26: Drafted from the user's review of the data viewer. The user chose one proposal for all four viewers.
- 2026-11-26: The user chose that every open into a viewer pane adds a tab, over keeping replacement on some paths.
- 2026-11-26: The user chose that a loaded tab stays loaded, as in the browser, and that the data viewer's budget
  applies to each file instead of every pane together. Moving the data viewer's rows into a helper is left out of this
  proposal.
- 2026-11-26: First critique pass. The key bindings, which collide with the map's style keys and the image viewer's Zoom
  to Fit, moved to an open question. Added the settled rule that read scope applies to each tab, which restores
  UTERM-015's rule. The program-facing rules moved into M1, ahead of every viewer. Corrected the budget rationale's
  wording and the facts on the browser's caps and on tab numbers. Added open questions on the image viewer's hidden
  tabs, an app-wide ceiling, a program's open, a new pane's empty tab, and Cmd-T for programs. Added impacts on
  UTERM-018's batch rule and M3, UTERM-040, UTERM-042, UTERM-054, and UTERM-055. Dropped UTERM-041 from Dependencies,
  since no milestone needs it.
- 2026-11-26: Second critique pass. Took captures out of the settled read-scope decision, since UTERM-054 holds that
  question open. Corrected the version facts: ScriptWire and the exec wire have one whole-number version each, and the
  viewers' events belong to their command schemas. Added impacts on UTERM-041 and UTERM-028, the routed opens that
  programs send, labels on options that add scope, and checks for waits, drops, and helper crashes.
- 2026-11-26: Third critique pass. Corrected ScriptWire: it already carries a tab on pane targets, and its version
  negotiation is UTERM-056's, not UTERM-028's. Native controllers keep today's meaning of `send`. Added the impact on
  UTERM-056, made the UTERM-054 impact depend on "What a program may reach", and added a check that events keep their
  meaning for callers on today's minor.
- 2026-11-26: A closing re-check of the third pass's fixes converged. Routed its checks on the version that gates each
  program open path, and added the terminal precedent from UTERM-054 to "What a program may reach".
- 2026-11-26: Review start: 6 milestones, 5 settled decisions, 6 risks, no live-after lines or row gates; 14 open
  questions; autonomous review of the whole draft at commit "Route UTERM-062's closing critique checks".
- 2026-11-26: What a program may reach: per-tab owners, with a hand-over rule at Run, Give Group, and reclaim.
  (autonomous, addition)
- 2026-11-26: Tab identity: keep today's model. (autonomous)
- 2026-11-26: An app-wide ceiling: the memory-pressure guard becomes a state, with a physical-memory ceiling as a
  backstop only if M2's first check shows the warning arrives late. (autonomous)
- 2026-11-26: Tab keys: all nine Select Tab commands in every viewer, with colliding keys left off. (autonomous)
- 2026-11-26: What a program's open does: the replace commands keep replacing, into the caller's tab, and a new `open`
  command adds a tab. (autonomous, addition)
- 2026-11-26: What a program addresses: a command with no tab acts on the caller's tab. Provisional until the review
  gate, since it is implicit state kept for each caller. (autonomous, provisional)
- 2026-11-26: A cap: no count cap, and a rate bound on a run's tab opens. Provisional until the review gate, since it
  bears on the user's 2026-11-21 ruling. (autonomous, provisional, addition)
- 2026-11-26: The saved layout's tab list: write the lowest version that holds the pane. (autonomous)
- 2026-11-26: A new pane's empty tab: a placeholder exists only while the pane holds no file, and the first open
  replaces it with a new tab owned by the opener. A drop selects the last dropped file's tab. (autonomous)
- 2026-11-26: What Cmd-T means to a program: refused, through its own hook, with a message naming `open` or `send`.
  (autonomous)
- 2026-11-26: The map's unsaved edits: unsaved work per tab, and one question per close act, UTERM-042's set closes
  included. (autonomous)
- 2026-11-26: Opening a file a tab already shows: adds another tab. (autonomous)
- 2026-11-26: What a hidden image tab keeps: what a detached pane keeps, with hidden backdrops yielding to on-screen
  content in any pane. (autonomous)
- 2026-11-26: A hidden tab's running work: pauses unless on screen, delivers alerts at once, and still serves its
  program's decodes. Filed `20261126-detached-image-zoom-wait-never-settles` for the same gap on detached panes.
  (autonomous)
- 2026-11-26: Coherence review. Fixed: after the caller's tab closes, a command with no tab is refused, never moved;
  the pressure guard still grants each lease's floor and resumes stopped loads at normal; the `send` label now says a
  program holds at most one data tab. Routed checks for drivers' own-pane grants, reopened tabs, the rate bound's key,
  and hidden text and map tabs. Added risks on the published contracts, program-opened tab memory, which is accepted,
  and UTERM-006 M5. Tagged as additions: the pressure state guard, unsaved work per tab, cross-pane backdrop reclaim,
  and the refusal hook for a program's tab open. (autonomous, addition)
- 2026-11-26: What a program may reach, reopened by the coherence review: a hand-over through the caller-owning contract
  would be wiped by every control change and refuse deployed callers. Reach now follows how the program came to the
  pane: a driver reaches every tab of its own pane, and group panes keep per-tab owners that survive control changes.
  (autonomous, addition)
- 2026-11-26: Coherence re-check. Fixed: a sort past its floor under pressure is refused with a notice naming pressure,
  and runs at normal; a missing return to normal falls back to today's rule instead of a ceiling; the rate bound keys
  on the run's grant, and on the source pane or sending app for routed opens under UTERM-018; a driver's new run starts
  with no caller's tab. Restated the published-contract risk with every refusal the design makes. (autonomous)
- 2026-11-26: Closing re-check: the caller's tab resets on the caller's next `open` as well as its next run, so the
  decision matches M1. Routed checks for the sort bug, the sort notice, a revoked driver's rate bound, and UTERM-018
  M5. This last fix came after the final pass, and no critic pass has checked it. (autonomous)
- 2026-11-26: Review gate, first answers: the user kept the rate bound on program tab opens, hidden image backdrops
  giving way to on-screen content, and per-tab owners. "What a program addresses" is still open at the gate: the user
  prefers that commands name a tab, and asked how a program finds and tracks its tabs.
- 2026-11-26: Review gate: the user chose that a program's command names the tab it acts on, replacing the
  provisional rule that acted on the caller's tab. It reopens how deployed callers behave, and adds how a program finds
  a tab to name.
- 2026-11-26: Review gate: every caller names a tab now, since no wire carries a compatibility promise before 1.0;
  commands take only an identity; a caller's own-tab alias and a find query return identities; "not open" and "not
  yours" share one error; aliases follow one documented naming convention. The version reset is its own proposal.
- 2026-11-26: Split with the user's approval. The rules that reach every applet moved to UTERM-064, and the reset of
  every wire to version 0 is UTERM-063. This proposal keeps the viewer side and depends on both.
- 2026-11-26: Review gate: kept all. The user kept the viewers' `open` command, the memory-pressure state guard,
  unsaved work reported per tab, and the refusal with directions for a program's blank-tab request.
- 2026-11-26: The user accepted the proposal.
- 2026-11-26: ADR candidate: a program knows the identity of every place it makes or fills, without guessing. The
  user asked for it at the review gate. Outcome: written as ADR-16, proposed.
- 2026-11-26: ADR candidate: stable tab identity across the program boundary. `adr-impact` found that no ADR covers tab
  identity for any applet. Outcome, 2026-11-26: Declined: applies ADR-16, and UTERM-064's amendment to ADR-02.
- 2026-11-26: ADR candidate: whether an open into an occupied pane adds or replaces, across applets. Outcome,
  2026-11-26: Declined: it fails Architecture. The rule governs where an open lands, which UTERM-018 decides for every
  open, and only the viewers change here. The browser already adds a tab.
- 2026-11-26: Scheduled as M1-M6 in queue.md, at the end. The row waits on UTERM-063 and UTERM-064.
- 2026-11-26: The proposals this one impacts were amended to match. UTERM-018 adds a tab on a routed open, a batch
  works like a drop, its replaced-document Reopen is withdrawn, and its M3 to M5 start after this proposal's M5.
  UTERM-009 carries its superseded-in-part markers. UTERM-040's pin commands name a tab. UTERM-041's driver-pane
  exemption covers the whole pane, and viewer group tabs carry the marker by owner. UTERM-042's set close asks Save,
  Don't Save, or Cancel for map tabs with edits. UTERM-054's tab scope counts a driver's own pane as wholly its own,
  and its open question gained tab titles. Two passages now cite UTERM-063 for version 0 instead of "before 1.0".
  UTERM-006 M5 is left to UTERM-065, which already names a tab.
- 2026-11-27: The user retired the `detach` and `reattach` lifecycle events, and ADR-05 is amended to match. No pane is
  ever detached, so the wording that leaned on a detached pane changed. A hidden tab behaves exactly as decided. The
  image viewer keeps its pause and release code, and the text viewer keeps its held file-watch change. Both are the
  applet's own off-screen state now, and nothing in the app calls them until M3 and M4 do.
  - Amended "What a hidden image tab keeps". It said "a hidden image tab keeps what a detached pane keeps today", that
    it releases "through the same code detach runs", and "a detached pane already keeps only its backdrop, so a hidden
    tab follows an existing rule". It now names the image viewer's off-screen code.
  - Amended "A hidden tab's running work". It said "on screen, meaning its pane is attached and the tab is selected".
    On screen now means selected. Its rationale said "ADR-05 stops what the user would notice but cannot see, and a
    hidden tab is not seen", and ADR-05 no longer says that. It also said "The detached-pane zoom wait has the same gap
    today", and that bug is fixed.
  - Amended M3. It said a hidden tab holds its file-watch changes "as a detached pane does".
  - Amended M4. It said a hidden tab releases "through detach's code", and that every gate tests "on screen", "attached
    and selected, not detach alone".
- 2026-11-27: Amended the UTERM-040 Impacts line for UTERM-040's amendment under UTERM-063. It said UTERM-040 "moves
  program pins into the document under schema 2.0". The map's schema stays 0.0, and the change lands in place.
- 2026-11-27: Amended for UTERM-070, with the user's approval at UTERM-070's review gate. The text had no such rule.
  - "Every user open adds a tab" gained: a tab whose file fails to load shows its failure in that tab, with no check
    before the tab opens.
  - M1 gained a check that a viewer with no tabs yet keeps its file when a chosen open fails its load. Its sent files
    kept per tab now follow UTERM-070's rule for sent files.
  - M2 to M5 each remove that viewer's aside load and supersede rule for the user's open. Each keeps the aside load for
    a program's replace into a named tab: `send` in all four, `show-markdown` in M3, and `show` in M4.
  - M2's budget for each file replaces UTERM-070's paired leases.
  - Added the UTERM-070 Impacts line.
- 2026-12-05: Amended for UTERM-075, whose decision "The opening budget replaces UTERM-062's rate bound on tab opens"
  the user made on 2026-11-29. It changes the rate bound the user kept at this proposal's review gate on 2026-11-26.
  Three places changed.
  - The Impacts entry for UTERM-018 said M3 and M5's opens gain "the rate bound on routed opens that add a tab, keyed on
    the source pane for `uniterm open`". They now gain UTERM-075's opening kind, keyed on the terminal session.
  - The risk "Program-opened text and map tabs have no memory bound" said a run at the rate bound accumulates tabs and
    the rate bound limits how fast. It now rests on the opening kind, which covers the viewer `open`.
  - M1's check said the rate bound on `open` keys on the run's grant and refuses as busy. The viewer `open` now spends
    the opening kind keyed by source, and past it is refused as `rate-limited`. UTERM-075 M2 builds it. M1 is not
    started. (user decision, UTERM-075)
- 2026-12-09: Built M1. Four guesses carry the run, and each is recorded here for the user's review. Nothing here
  records a choice of the user's.
  - (run best guess) Viewers have one tab until M2 to M5, so `open` cannot add a tab beside a file. A literal build
    would have made `open` replace the document on a pane that shows one, and a replace is not what `open` means. So
    `open` works only on a pane that shows no file, and it replaces the placeholder tab with a new tab owned by the
    opener. On a pane that shows a file it is refused with a message. If the guess is wrong, `open` replaces the
    document on an occupied pane, and the refusal and its test go. It narrows the user's kept decision "What a
    program's open does", so that decision carries a `**Pending override:**` line, and "ADR Deviations" lists the
    ADR-15 reading. (run best guess, override pending)
    - M1's check said "The new `open` command on the text, image, and map viewers adds a tab and selects it". It now
      says `open` reads a file into a pane that shows none, is refused on an occupied pane, and adds beside a file
      once the viewer holds several tabs.
    - M1's check said "The source-swap path takes each open as its own tab: N rapid opens, or N dropped files, add N
      tabs in order, and none supersedes another". It now builds the shared add path and proves it on a multi-tab
      fixture, since no viewer holds several tabs yet.
    - M1's check said "Each tab keeps its own notices. A hidden tab's load notice names its file, and a new tab's load
      never drops another tab's notices". It now builds the shared record and proves it on the same fixture.
    - M1's check said "A tab brought back by Reopen Closed Tab is the user's, whoever owned it before". It now builds
      the shared owner prune on every tab report, and proves it on the fixture, which brings a tab back under its
      old ID.
    - M3 to M5 each gained the add-beside check for `open`. M2 to M5 each gained the check that the viewer adopts the
      shared pieces. Neither check existed before. (run best guess)
  - (run best guess) Viewers have an owner contract of their own, `ViewerTabOwning`, and the caller-owning contract is
    not amended. M1's check allowed either. If the guess is wrong, `CallerOwning` gains a mode, and the viewers adopt it.
  - (run best guess) "A viewer has tabs" means `TabAddressing`, a command that names a tab, and not `TabOpening`, an
    applet that can open a tab. A viewer cannot yet open a tab, but its commands already name one, so `send` must
    require it. If the guess is wrong, `send` keeps a selected-tab fallback for viewers until they gain tabs, which
    UTERM-064 forbids.
  - (run best guess) A capture draws a blank title for each tab whose file the caller may not read. M1 gained the check.
    The "Read scope applies to each tab" decision left captures to UTERM-054, which settled that a capture never shows
    a file the caller may not read. A title names the file, so this follows from that answer and adds no scope. If the
    guess is wrong, a capture shows every title, which reopens UTERM-054's rule for tab bars.
  - (correction of fact) The Impacts entry for UTERM-054 and UTERM-055 said `20261122-capture-bypasses-image-viewer-read-scope`
    was an open bug. The bug file and the index say it is fixed, for all four viewers. The entry now says so.
  - (correction of fact) M2's last check said a sort after a warning "closes"
    `20261126-memory-warning-stops-sorting-in-open-data-panes`. That bug is fixed, so the check now says M2 keeps the
    fix for several files.
  - The viewers' `open` and `send` take the file as the host opened it in the caller's read scope, so no path crosses
    to the viewer as text. The text viewer's remote schema listed no `open` until a window test caught it.
- 2026-12-09: Built M2. The user answered the question of how M2 measures memory with "Measure without real
  pressure (Recommended)". That answer changed the text below. The other choices are run best guesses for the user's
  review. Only the first bullet records the user's answer. Every other choice is a run best guess.
  - (user decision) "An app-wide ceiling for data files" said "No sized ceiling is added. (autonomous, addition)" and
    "The first check of M2 measures, by dropping 20 large files, whether the system delivers the return to normal, how
    long a warning lasts on a busy machine, and whether the warning arrives before swapping slows the terminals. If the
    warning arrives late, an app-wide ceiling sized against physical memory joins the guard as a backstop." The user
    answered "Measure without real pressure" on 2026-12-09. M2 measures each file's footprint, injects the pressure
    signal in tests, and builds the physical-memory backstop. The 20-file observation is a hand check left to the
    user.
  - (run best guess) The footprint of a loaded file, measured by `make data-footprint` on a machine with 36 GiB of
    physical memory and 14 cores, macOS 26.7.3 (25G342), built by `swift test -Xswiftc -O`. It compares the process
    footprint a load adds with the bytes the lease was charged.

    | File | Rows | Charged bytes | Footprint added | Ratio |
    | ---- | ---- | ------------- | --------------- | ----- |
    | 8 MiB | 140,000 | 11,559,813 | 12,075,032 | 1.045 |
    | 32 MiB | 540,000 | 44,906,273 | 47,366,168 | 1.055 |
    | 128 MiB | 2,080,000 | 174,372,493 | 136,839,264 | 0.785 |
    | 512 MiB | 8,240,000 | 694,075,448 | 536,265,088 | 0.773 |

  - (run best guess) The ceiling is half of physical memory in charged bytes, `sharedCeilingFraction`. The footprint
    exceeds the charge by 4 to 6 percent on files of 8 and 32 MiB. So the ceiling bounds the footprint at about 0.53 of
    physical memory on small files, plus the process baseline. On large files it bounds it lower. If the guess is
    wrong, the fraction changes in one place.
  - (run best guess) The production budget runs the state guard. The event fallback, which ends only the loads running
    at a warning, stays in the budget as a policy chosen by an init value, and no build option or setting picks it
    now. If the guess is wrong, the fallback goes, or a setting picks it.
  - (run best guess) A load that pressure stopped resumes from the top of the file, so the file is read twice. The rows
    already shown stay until the new read passes them. If the guess is wrong, the loader keeps its place and reads the
    file once.
  - (run best guess) Resumes run one at a time, the selected tab's first, after the level returns to normal. If the
    guess is wrong, every stopped load resumes at once.
  - (run best guess) At most 4 loads read at once across the pane's tabs, the selected tab's first. If the guess is
    wrong, the limit changes in one place.
  - (run best guess) A pane keeps the last 20 closed tabs, and they ride in the undo state, never in the saved
    layout. If the guess is wrong, the depth changes in one place.
  - (run best guess) A restored tab that was never selected reads its file when it is first selected, with the restore
    origin, so its warnings are demoted as a restored pane's are. A reopened tab is the user's act and reads with the
    user origin. If the guess is wrong, a restored hidden tab reads with the user origin.
  - M2's memory-pressure check said the first check "measures, by dropping 20 large files, whether the system reports
    the return to normal". It now measures each file's footprint and tests the guard with an injected level.
  - The Risks bullet said the guard holds "unless M2's first check falls back to today's rule. That check measures
    whether the warning arrives in time, and adds a physical-memory backstop if it does not." It now says the backstop is
    built and the timing is a hand check.
  - (run best guess) "The saved layout's tab list" said the payload holds the tab array "alone, with no flat fields
    beside it". It now also holds the selected tab's index, since a restore must select the tab the user had. If the
    guess is wrong, a restore selects the first tab.
  - (run best guess) M2's send bullet said the viewer's "send path no longer cancels a user's waiting swap". It now
    says that of a send into a data tab, and keeps the shared cancel for the viewers that still swap. If the guess is
    wrong, the shared cancel goes now, and the text, image, and map viewers lose it before their own milestones.
  - (run best guess) A load that reaches the ceiling ends with its rows and a notice, and does not resume on its own.
    A resume would loop against the same ceiling. If the guess is wrong, a stopped load resumes at normal.
  - (run best guess) A hidden tab reads its file when first selected, and a new tab starts its load at once. The gate
    starts the selected tab's load first. If the guess is wrong, a new tab loads only when selected.
  - (run best guess) The viewer's tab commands, next, previous, numbered, and last, are available only with more than
    one tab. New Tab is always available.
  - (run best guess) "ADR Deviations" gained two entries, for ADR-18 P1 and P4 and for ADR-15. Each reads the ADR for
    the data viewer's tabs, and each says what ends the deviation.
  - (run best guess) A program's send whose load pressure stops before any row ends the send with a warning and keeps
    the old table. The abandoned file does not come back at normal. A resume after the program saw a failure would show
    content nobody asked for then. If the guess is wrong, the send's load waits and resumes.
  - Found and fixed: a pane restored with several tabs drew no bar until its first change. A send into a named tab
    started the tab's record in the selected tab's folder. Every session competed in the load gate as selected.
- 2026-12-09: Built M3. Every choice below is a run best guess for the user's review. Nothing here records a choice of
  the user's. The user's decision "What a program's open does" and its `**Pending override:**` line are unchanged.
  - (run best guess) The text viewer's `open` adds a tab beside the file, as M3's check says. The Pending override line
    on "What a program's open does" said M3 to M5 restore add-beside, so the text viewer's part of it is built. The
    image and map viewers keep the refusal until M4 and M5. "ADR Deviations" said the ADR-15 reading ended "as each
    viewer gains tabs in M3 to M5". It now names the image and map viewers and says the text viewer's ended in M3.
    `ViewerOpen` takes the add-beside wording as a parameter, so the image and map schemas read as before.
  - (run best guess) A controller's keys reach a text pane's shown tab only when the key owner reaches that tab. The
    key route judged the pane before, since a pane held one body. M3 added the bullet to its checks. If the guess is
    wrong, the route judges the pane again and a program's tab takes keys the owner has no claim on.
  - (run best guess) A `wait` that names one tab with another tab's handle is refused as not found, in both directions.
    If the guess is wrong, a handle answers through any tab, and the read scope judges the handle's own tab.
  - (run best guess) A tab holds at most 32 handles. If the guess is wrong, the number changes in one place.
  - (run best guess) A hidden tab's deleted-file notice and segment apply at once, and only its content changes are
    held. M3 said a hidden tab holds "its file-watch changes" and applies them when selected. A deletion held until
    selection would hide a notice the user needs now. If the guess is wrong, a deletion waits like a content change.
  - (run best guess) A new tab starts with its sidebar hidden, and does not take the sidebar of the tab before it. If the
    guess is wrong, a new tab copies the shown tab's sidebar state.
  - (run best guess) At most 4 decoder helpers run at once across the pane's tabs, the selected tab's first. A drop of
    many Word-processor files would otherwise start every helper together. The limit is the data viewer's number from
    M2. A program's aside decode of a helper-decoded file goes through the same gate as a tab's own decode, so the
    bound holds for both. The first run gated the tab's own decode only. If the guess is wrong, the limit changes in
    one place.
  - (run best guess) `bodyPassesControllerKeys` is true when any tab shows or will show Markdown. The adoption request
    reads the pane, not a tab. If the guess is wrong, the request names the shown tab only.
  - (run best guess) `scroll` and `find` on a hidden tab are allowed and never select it. A tab that has no view yet is
    refused with "the tab shows no document". If the guess is wrong, a hidden tab refuses both.
  - (run best guess) The pane's aside load for a chosen file acts on the selected tab. A program's `show-markdown` and
    `send` act on the tab they name and never cancel a user's waiting swap.
  - (run best guess) A pane keeps the last 20 closed tabs, with an inline text kept, as the data viewer does.
  - (run best guess) The pane's badge reserve goes on the tab bar when it shows, and on the shown tab's find bar
    otherwise.
  - (run best guess) A one-tab pane writes the tab's own version. M3 said "The written payload version is the highest any
    tab needs". It now says a one-tab pane writes 1 or 2 and several tabs write 3, so an older build reads a one-tab
    pane. If the guess is wrong, every pane writes 3 and an older build refuses it.
  - (run best guess) The page drawer is one for the pane, not for each tab.
  - (run best guess) A hidden tab's Markdown render settles because its page is parked in the window. M3 had no such
    check. The ADR-08 reading is that a render the user cannot see must still end. If the guess is wrong, a hidden
    tab's render waits for its tab to be selected, and a program's `wait` on it times out.
  - (run best guess) A tab is off screen when it is not the selected one, or when the pane's view is off screen. The
    first run set the flag only when a selected tab left, so a restored tab nobody selected held no change and skipped
    the park. The flag now follows from the selection. If the guess is wrong, a restored hidden tab applies a file
    change at once and its Markdown render may not finish.
  - (run best guess) The key owner's tab check applies to a pane with more than one tab. A pane with one tab keeps the
    pre-tabs route, so a driver anchored to a one-tab member of a connection's group keeps its keys. If the guess is
    wrong, a one-tab pane whose tab the group owner owns gives its anchored driver no keys.
  - Found and fixed: a failed program send into an unread restored tab left the tab on "Opening...", since the send gave
    up the tab's restore read before it ran. The commit already clears the read, so the early clear is gone.
- 2026-12-09: Built M4. Every choice below is a run best guess for the user's review. Nothing here records a choice of
  the user's. The user's decision "What a program's open does" and its `**Pending override:**` line are unchanged.
  - (run best guess) One decode helper serves a pane, and each tab holds a view of it. If the guess is wrong, each tab
    owns a helper. The pane queue, the open queue, and the dropped-source reopen go, and "behind the selected tab's
    requests" has nothing to order.
  - (run best guess) The pane's queue serves a hidden tab's request after the selected tab's, until the request has been
    passed over 8 times. "A hidden tab's running work" said the still decodes run "behind the selected tab's requests"
    and gave no bound. A selected animation could starve a hidden tab's `show` until its time bound failed it. That
    decision now carries the bound. If the guess is wrong, the bound goes and a hidden
    request can wait as long as the selected tab keeps asking.
  - (run best guess) A program's `open` loads the file in the new tab as the tab's own first load, through the descriptor
    the host opened inside the caller's read scope. A failed open shows its reason in that tab, owned by the opener, and
    no empty tab stays. Prior text: "A program's `open` makes the new tab empty and loads the file beside it ... A failed
    open leaves an empty tab". The review found the empty tab. The load reads the host's descriptor, so it does not
    read the file again by name outside the host's check. If the guess is wrong, `open` loads beside an empty tab.
  - (run best guess) A hidden tab opens its source only when no other tab has an open or a first still outstanding, one
    at a time. The wire's open keeps no list of sources to protect. If the guess is wrong, the wire's `keeping` becomes
    a list and the protocol version moves.
  - (run best guess) A new tab sorts by name and takes nothing from the tab beside it. This is hidden state flow. Today
    a replaced source carries the old source's sort, so a new tab could have inherited the shown tab's sort. If the
    guess is wrong, a new tab copies the shown tab's sort.
  - (run best guess) A tab's zoom and position are live state. A restored or reopened tab comes back at fit, and the
    saved record gains no field. This is hidden state flow, since the tab keeps a value that no saved form holds. If the
    guess is wrong, the record gains fields and the payload version question reopens.
  - (run best guess) The palette lists Select Last Tab, which has no key since Zoom to Fit holds Cmd-9. "Tab keys that
    collide with viewer keys" says so, and the shared tab commands listed no numbered command until now. The shared
    command takes the rule from its `keysOff` set. If the guess is wrong, the listing reverts in one expression.
  - (run best guess) A helper that ends tells the tab that owned the lost request, or the first outstanding open, and
    tells every other tab nothing visible. Each of those tabs keeps its image and opens its source again at its next
    request, or when it is selected. If the guess is wrong, the selected tab shows the message.
  - (run best guess) A hidden tab's aside load that loses its source to another tab's request opens it once more, and
    fails as a decoder failure if that is lost too. If the guess is wrong, the first loss fails it.
  - (run best guess) An aside load's time bound starts when its decode reaches the helper. A wait behind other tabs'
    requests does not count. If the guess is wrong, a hidden `show` can fail while it waits.
  - (run best guess) A reclaimed tab shows "Opening…" from the moment it is reclaimed, and a program's `zoom` on it
    answers as a tab with no image does. If the guess is wrong, a reclaimed tab keeps a smaller placeholder image.
  - (run best guess) A restored tab first selected later loads with the restore origin, and a reopened tab with the user
    origin, as M2 does.
  - (run best guess) One bad entry in a saved pane refuses the pane. "ADR Deviations" now names the image viewer. Prior
    text: "one unreadable tab entry in a saved data viewer pane refuses the whole pane". If the guess is wrong, the
    restore skips the entry and writes the rest back.
  - (run best guess) Each tab emits its own `shown` event, and a driver that attaches gets one for each tab that has
    settled. If the guess is wrong, the pane emits only for the selected tab.
  - (run best guess) "ADR Deviations" now narrows the first bullet to the map viewer. Prior text: "a program's `open` on
    an image or map pane that already shows a file is refused until that viewer holds several tabs", with the deviation
    ending "as the image and map viewers gain tabs in M4 and M5". The third bullet now names the image viewer. Prior
    text: "in the data viewer and in the text viewer".
  - M4's bullets changed in these places. The bullet on the shared pieces said "the per-tab notices". It now says the
    naming rule for a hidden tab's notices, since the image viewer posts its notices as they happen and a derived list
    would swallow one that legitimately repeats. The bullet on zoom said "Each tab keeps its own zoom, position, and
    folder place". It now says zoom and position live while the tab does. The off-screen bullet said the release runs
    "through the viewer's existing off-screen code". That code never released the cached neighbors, so M4 extends it. The
    running-work bullet said "behind the selected tab's requests" and now carries the bound. The crash bullet said "shows
    a failure in the tab whose request was in flight, which can be a hidden tab's prefetch. The other tabs decode again
    on their next request". A prefetch loss is silent in this viewer, and the other tabs now keep their images and open
    their source again. The relaunch bullet gained the saved versions.
  - M3's As built said "The image and map viewers keep the empty-pane rule for `open`, and a test pins the text of their
    schemas and refusal." It now names the map viewer alone, and says the image viewer kept the rule until M4.
  - Hidden state flow, for the user's review. A new tab's sort, and the loss of zoom and position across a restore, are
    above. A hidden tab's first decode size read a view that was never laid out, and fell back to 2048 pixels and to
    the main screen's scale. The pane now sets each tab's size and scale source when it makes the tab and when the
    body resizes. A program's `send` passes the selected tab's directory, and the viewer swaps in the named tab's own.
    Save As, a metadata panel, and drag-out do not exist in the image viewer, so M4 builds none.
  - Found and fixed: a tab that held nothing but a load in flight counted as a placeholder, so an add replaced it.
- 2026-12-09: M4 review fix round. Every choice below is a run best guess for the user's review.
  - Corrections of fact to M4's first As built and log entry. They said the pane has one lease, but each tab made its own.
    The pane now makes the one lease. They said a hidden tab keeps only its backdrop, but a leaving tab kept its cache,
    its prefetch, and its frames. They said a hidden tab decodes at the pane's size, but it read a view never laid out.
    They said a reclaimed tab registered its backdrop, but a tab that loaded while hidden was never on the list, and a
    hidden tab's own reservation could take another hidden tab's backdrop. Registration now follows the state, and only
    an on-screen tab reclaims. A request for an evicted source was refused with a message, and now ends as a lost source
    that reopens quietly. A program's `open` left an empty tab on failure, and the shipped `sourceSwap.cancel()` calls
    in the send path stayed. The `open` now loads in the tab, and the calls are gone.
  - Amended "A hidden tab's running work". The `**Pending override:**` line recommended the bound of 8 passes. The
    decision was autonomous, so no user's decision stands against it. The bound is now in the decision. Prior text: the
    still decodes run "behind the selected tab's requests", with no bound. The pending line read: "a hidden tab's request
    goes behind the selected tab's requests until it has been passed over 8 times, and then it goes next." If the guess
    is wrong, the bound goes and a hidden request can wait as long as the selected tab keeps asking.
  - (run best guess) A reclaimed tab shows "Opening…" through a message in its view, and its phase stays as it was. A
    tab that is reclaimed then stays quiet, so a wait for quiet never hangs on it. If the guess is wrong, the phase moves
    to opening.
  - Correction of fact. The round before this one said the aside's timer "runs twice the helper's bound", that "At one
    bound it raced the helper's check", and that the margin fixed it. The doubling was already there before M4, and a
    longer wait cannot fix an order. When the timer ends the aside first, the helper's end that names the aside's request
    reached the tab with no live aside, fell to the general end, and cleared the image on screen. The tab now treats
    that end as the aside's own loss and opens the shown source again, so the outcome never depends on the order. A test
    ends the aside through the timer's path and then delivers the helper's end. It failed before the change.
  - (run best guess) A restored tab nobody selected takes its title from its saved path. A tab with a current image
    keeps that name, and a folder with none keeps the placeholder. If the guess is wrong, the bar shows the placeholder
    for tabs that never loaded.
  - (run best guess) The reclaim flag clears in the reset every load goes through. A show or an aside that commits into a
    reclaimed hidden tab then leaves nothing for the selection to retry. If the guess is wrong, the selection decodes the
    file a second time.
  - (run best guess) The wait guard that refused another tab's handle is gone. The table lookup in the wait already
    answers "no result under that handle", and the test of a handle across two tabs passes without the guard.
  - The guard removals, each run for a test that fails without it: the source mirror's forgetting of evicted sources
    fails the evicted-source test, the palette listing of Select Last Tab fails the built-in commands test, and the
    pane's refusal of a hidden tab's reclaim fails the test that a hidden load takes no backdrop.
- 2026-12-09: Built M5. Every choice below is a run best guess for the user's review. Nothing here records a choice of
  the user's. The user's decision "What a program's open does" and its `**Pending override:**` line are unchanged.
  - (run best guess) `MapViewerApplet` stays the pane's public name, and the per-file state moved into `MapTab`. The
    public name keeps the type declaration, the command set, the restoration entry, and the tests' reach. If the guess
    is wrong, the pane takes a new name and every reference moves.
  - (run best guess) The host gained one call, `applet(_:askUnsaved:lifetime:)`, that answers save, discard, or cancel.
    "The map's unsaved edits across tabs" says a close asks one question listing every tab with edits, and the host's
    confirm call answers only yes or no. The default answer is cancel. If the guess is wrong, a close of a map with
    edits asks the old yes-or-no question and the Save choice is lost.
  - (run best guess) `Applet.unsavedWork` is a list of entries that each name a tab, in place of one label. The window,
    the pane close, quit, and the set closes all read the list. If the guess is wrong, the window reads a joined label.
  - (run best guess) Don't Save closes the tab and keeps its unsaved pins in the closed record, so Reopen carries them.
    M5 says a tab closed with Don't Save and reopened "behaves as a closed pane's undo does today". The reopened tab
    reads its file and applies the pins over it, and counts as unsaved work. If the guess is wrong, Reopen shows the
    file as it is on disk and the pins are lost.
  - (run best guess) A drop of several files adds a tab for each, in order. M1's check refused several dropped files
    with a warning, and "A new pane's empty tab" and the drop rules say a viewer takes several. If the guess is wrong,
    the map refuses a drop of several files.
  - (run best guess) A pane that holds no file and no edit gives its placeholder to the first open, and keeps the
    placeholder's style and region. If the guess is wrong, the first open adds a tab beside an empty one.
  - (run best guess) At most 4 map tabs read a file at once, the selected tab's first. The gate lifted from the text
    viewer is shared as `ViewerLoadGate`, and the text viewer uses it now. If the guess is wrong, each tab reads at once
    and a drop of many files starts them all.
  - (run best guess) A restored tab nobody selected builds no map view, and it saves its record back unchanged,
    including fields this build does not know. If the guess is wrong, every restored tab builds its view at launch.
  - (run best guess) A hidden tab does not ask for a place name. It asks while it is selected. If the guess is wrong, a
    hidden tab asks MapKit for names the user cannot see.
  - (run best guess) Each tab has its own undo manager, so Undo in one tab never undoes another's edit. If the guess is
    wrong, the pane shares one stack and an undo can reach a hidden tab.
  - (run best guess) A one-tab pane writes the tab's own record at version 1, and several tabs write version 2. A pane
    with one tab and the flat undo-only part is still read. If the guess is wrong, a one-tab pane writes version 2 and
    an older build cannot read it.
  - (run best guess) The saved-state revision is a counter the pane moves on every write to the tab list, the selection,
    or a tab's record, where the map reported none and the window compared. If the guess is wrong, the window compares
    the description again on each check.
  - (run best guess) The pane's Select Tab 1 to 3 have no key, since the styles hold Cmd-1 to Cmd-3. The palette lists
    them. Select Tab 4 to 8 and Select Last Tab take the shared keys. If the guess is wrong, the styles move.
  - The `addsBeside` parameter of `ViewerOpen.schema` and `tabOpenRefusal`, both false branches, and `occupiedRefusal`
    were true or dead for all three viewers that take `open`. The fix round removed them, with the test assertions that
    pinned their text. The schema and the refusal now state the add-beside rule only.
  - (run best guess) One bad entry in a saved map viewer pane refuses the pane, as in the other tabbed viewers. "ADR
    Deviations" for ADR-18 now names the map viewer and says every tabbed viewer follows it. If the guess is wrong,
    the restore skips the entry and writes the rest back.
  - (run best guess) The pin list's shown or hidden state is a pane choice. A tab the user adds or selects follows it.
    This differs from the text viewer, where a new tab's sidebar starts hidden. If the guess is wrong, each map tab
    holds its own pin list state and a new tab starts with the list hidden.
  - A save for a reopened tab reads its file with the user origin, as the tab's own first read does. It read the file
    with the origin the pane started with, so a failure after a restore showed only as a lesser unseen signal.
  - M5's bullets changed in two places. The Save As bullet said each panel "names or selects the tab it saves". The
    panel's message names the file and nothing selects the tab. It also gained the `askUnsaved` call. The ADR
    Deviations first bullet said the deviation ends "as the map viewer gains tabs in M5". It now says it ended, and
    that no viewer carries it. Its third bullet now names the map viewer. M3's As built said the map viewer keeps the
    empty-pane rule. It now says it kept it until M5.
  - Hidden state flow, for the user's review. A new tab takes no style or region from the tab before it, except a
    placeholder that gave way. A program's `send` passes the selected tab's directory, and the pane swaps in the named
    tab's own.
  - Hidden state flow, for the user's review (run best guess). The pin list's shown or hidden state is held by the pane
    and not saved. A tab the user adds or selects shows or hides its list as the pane's state says, and the pin list
    command flips it for the selected tab. The text viewer's new tab starts with its sidebar hidden instead. If the guess
    is wrong, each map tab holds its own state and a new tab starts with the list hidden.
  - Tests added in the fix round: a Save that is cancelled partway, and a Save for two tabs. Each Save As panel's
    message. A hidden tab's alert naming its file. A hidden tab's place name asked only once it is selected. Undo in
    one tab leaving another tab alone. A map open that adds a tab beside the file, and its failed case. A save that
    reads a reopened tab with the user origin. A restore that keeps an unknown field of an unselected tab through a
    save. The host side of the unsaved question: each button's answer, a lifetime that ends while the question shows,
    a lifetime that already ended, and one question for two tabs. The shared load gate's ordering rule is tested with
    the gate. The data viewer keeps its own gate, so that rule has two owners. Amended 2026-12-09; see Decision Log.
  - Tests changed with the behavior: the aside-load, drop, open, and refusal tests that encoded one tab, the saved-form
    tests, the built-in commands test, the window test for the authority marker, and the open-text test. The marker
    test now owns the tab by the connection first, since a pane-level marker no longer stands for a one-tab map.
- 2026-12-09: Fix round after the row review of the viewer tabs. Every entry here is the run's, and no user decision
  changes. The user's decision "What a program's open does" and its `**Pending override:**` line are untouched.
  - A map tab closed, or whose load was replaced, while it waited for a read slot still read its whole file and held the
    slot. It now checks that it is current once it holds the slot, as the text viewer does, and gives the slot back
    without reading. The file open and the aside load share the check. Tests pin both.
  - Tests added: a tab closed while it waits for a slot reads nothing, an aside load replaced while it waits reads
    nothing, and each map tab keeps its own style and region through switches both ways. M5 listed the last one, and no
    test held it.
  - Tests changed: the sheet waits in the unsaved hand-off tests and the close dialog test are bounded and fail with a
    message. The ordered-add tests use gated answers in place of sleeps.
  - Amended: the M5 entry above said the load gate's ordering rule "has one owner, with the gate's own tests". The data
    viewer keeps its own gate, so it has two owners. Prior text: "The load gate's ordering rule has one owner, with the
    gate's own tests."
  - Amended: M1's As built said "The multi-tab pieces have no viewer that uses them yet", "M2 to M5 adopt the pieces, and
    M3 to M5 add `open` beside an existing file", and that M2 to M5 "remove the send path's cancel of a user's waiting
    swap, which stays while a viewer replaces on a user open". Those were true when M1 was built. They now say what held
    then and what holds now. Prior text is in the quoted phrases.
  - Left for the user, found by the row review and not fixed here: the dead replace-on-open path and the load-failure
    banner in `SourceReplacing` and its host chain. The close, reopen, and select orchestration copied across the four
    tab files of the viewers. The two load gates, the shared one and the data viewer's. The swapped file names in the
    text, image, and map viewers. The data viewer tests' polling. The data viewer's pushed `isSelected` flag.
  - Also fixed, outside the review's list: the unbounded sheet wait in the close dialog test, the same loop as the
    hand-off tests had. The doc comment of the shared tab tests said no built-in viewer holds several tabs, and now
    says they all adopt the pieces.
- 2026-12-09: Final review of the run. The M1 As built rewrite above now carries its "Amended" marker. Its claim that
  M2 to M5 removed the send path's cancel was wrong: the cancel is still in the code and no viewer reaches it. Under
  Impacts, the two UTERM-042 entries are one. Prior text of the second: "UTERM-042 — M5 built the Save, Don't Save,
  and Cancel question for a set of tabs that holds map tabs with edits, through `askUnsaved`." (run)
- 2026-12-10: The memory-pressure hand check now reads the same in the three places that name it. M2's check listed
  "whether resumed loads bring the warning straight back" as its third part. The open-question text and M2's As built
  listed "whether the warning arrives before swapping slows the terminals". None of the four parts was observed, since
  the user answered on 2026-12-09 to measure without real pressure. So each place now lists all four. This is a run's
  best guess. Listing both drops nothing, and a tester watches for both. See
  `spec/bugs/20261210-proposal-text-stale-after-later-changes.md`.
- 2026-12-11: M6 is done. The user reported the hands-on check: "Looks good to me in 4 viewers in all 5 steps."
- 2026-12-11: Correction of fact. "What a program's open does" carried a pending line that had ended. It held only
  until each viewer had tabs, and M3, M4, and M5 built add-beside in the text, image, and map viewers. The decision
  is built as the user wrote it, so the line is removed. It read:

  > **Pending override:** until a viewer holds several tabs, `open` works on a pane that shows no file and is refused on a
  > pane that shows one, and M3 to M5 restore add-beside. A viewer holds one tab until its own milestone, so a literal add
  > has no tab to sit beside and would replace the document, which `open` does not mean. Recommended by the run that built
  > M1 (run best guess).

## References

- ADR-02: panes are addressed by stable ID
- ADR-03: restore never runs a program
- ADR-04: applet keys
- ADR-05: close guards
- ADR-06: each applet versions its own payload
- ADR-07: failure isolation
- ADR-08: the main thread never waits on outside work
- ADR-10: helpers run sandboxed
- ADR-11: a command with an effect replies at once
- ADR-13: external wires stay compatible
- ADR-14: a controller controls what it opened
- ADR-15 (proposed): an action means one thing, whoever starts it
- [ADR-16](../adr/ADR-16-a-program-can-name-what-it-made.md) (proposed): a program can name what it made
- [UTERM-081](UTERM-081-a-controller-can-command-the-tabs-of-a-restored-pane-it-adopts.md), which hands a terminal or browser member only the tabs its group's controller opened, where a
  viewer gives every tab
