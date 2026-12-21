# UTERM-054: Screenshot a Pane or Tab

**Status:** implemented
**Created:** 2026-11-22
**Updated:** 2026-11-29

## Dependencies

- UTERM-004, for the control framework a program's capture is granted under
- UTERM-005, for the browser's tabs and web views
- UTERM-019, for the handle and chunked result reads and the per-result byte cap

## Impacts

- UTERM-019 — "Full-page snapshot" and M4. This proposal's M2 builds the full-page route and the clamp on pixel area.
  UTERM-019 builds no snapshot command and reuses neither. Amended 2026-11-28; see Decision Log.
- UTERM-019 — the browser capture permission, the snapshot command, and the rule that next-events is the only command
  that waits. UTERM-019 is amended before its M1 ships so one pane capture power covers every applet and the snapshot
  takes this proposal's held reply. See "How a program's capture power relates to browser capture". Whichever proposal
  ships first adds the power's name to the descriptor. Amended 2026-11-28; see Decision Log.
- UTERM-055 — "Where a program's capture command lives" and "What an unselected tab or a hidden pane captures". Exec
  drivers reach this proposal's host capture, its reason kinds, and its tab scope through UTERM-055's exec frames, which land in
  place at exec protocol version 0 under UTERM-063. Amended 2026-11-27; see Decision Log.
- UTERM-048 — the pane inspector lists a pane's facts. A capture of the inspector's pane is an ordinary capture, and
  the inspector needs no change.

## Summary

The user copies a screenshot of the current pane or tab to the clipboard as a PNG, or saves one to a file. Each applet
captures its own content through an optional capability, so no screen capture and no Screen Recording permission is
involved. The browser also captures a full-length page. Scripts and controllers take the same captures under a granted
power.

## Motivation

There is no way to capture a pane today. macOS's own screenshot tool needs the user to frame the pane by hand, picks up
the host's focus border and badges, and cannot see a web page past its viewport. Sharing a terminal's output, a map, or a
page as an image takes several steps and a crop.

The capture has to come from each applet. A screen capture needs Screen Recording permission. Generic AppKit view
capture renders ordinary views, but it misses content that a view does not draw itself. A web view, a map view, and the
terminal's Metal surface are all of that kind. Applied by default, it would save a blank area and report success.

No production code captures images today. The UI tests capture panes with `XCUIElement.screenshot()`, which is test-only.
UTERM-019 planned a browser snapshot for controller scripts, with a handle, chunked reads, and a full-page route. That
snapshot now lives in this proposal's host capture. Amended 2026-11-28; see Decision Log.

## Design Decisions (Settled)

### Each applet captures through an optional capability

Decision: capture is an optional capability sub-protocol on the applet contract, as `AppletCommandHandling` and
`TabOpening` are. The host checks for it with `as?`. An applet that does not adopt it offers no screenshot command, and
its menu items and palette entries are disabled or absent. The capability returns an image, or an error that says what
could not be captured. Capture never reads the screen, so it needs no Screen Recording permission.

Rationale: from the idea's chosen design. Each applet knows which of its views draw their own content and which do not.
ADR-05 lets each applet decide how it responds. A capability the applet lacks is unrepresentable as a command, so no
applet reports a blank capture as success.

### AppKit view capture is an opt-in helper

Decision: a shared helper renders an AppKit view hierarchy into a bitmap, through `bitmapImageRepForCachingDisplay` and
`cacheDisplay`. An applet calls it for views it knows draw themselves. It is never the default for an applet that does
not adopt the capability. An applet whose view mixes kinds, such as a toolbar over a web view, composites its own parts.

Rationale: from the idea's chosen design. The helper would save a blank area for a web view, map view, or Metal layer.
Making it opt-in keeps that failure out of every applet that did not check.

### A tab is its content; a pane is the applet's view

Decision: a tab screenshot is the selected tab's content alone, without the tab bar or toolbar. A pane screenshot is the
whole applet view, including the applet's own tab bar and toolbar. Both leave out what the host draws around and above
the applet: the gutter, the focus border, the control and asking badges, and the exec strip. The window's status bar
belongs to the window and is never part of a pane.

Rationale: from the idea's chosen design. The host places its frame and overlays as siblings of the applet view, so
capturing the applet view already leaves them out. The user's screenshot then shows what the applet shows, with no host
state in it.

### Copy and save are separate commands

Decision: the user gets Copy Screenshot, which puts a PNG on the general pasteboard, and Save Screenshot As…, which opens
a save panel for a PNG file. The save writes atomically off the main thread, through the write the map viewer's Save As
shares: a uniquely named temp file beside the target, swapped in with `replaceItemAt`. A failed write raises an alert
that names the file and keeps the earlier one. Amended 2026-11-28; see Decision Log.

Rationale: the user chose both. Copy serves pasting into a chat or a document. Save serves keeping a file.

### The browser captures the viewport, and offers a full page

Decision: the browser's tab and pane screenshots capture the visible viewport through `WKWebView.takeSnapshot`. A
separate full-page command captures the whole document, through a route M2 built: rasterized `createPDF` output of a rect
covering the content size, since `takeSnapshot` leaves everything past the viewport blank. The pixel area is clamped
before rendering, by cropping to the top left. The full-page command exists only for the browser, and captures the
tab's content without chrome. Amended 2026-11-28; see Decision Log.

Rationale: the user chose this. The plain command matches every other applet. A full-length page is the one capture the
macOS tool cannot take. Building the route once keeps one full-page implementation and one clamp.

### Capture never blocks the main thread

Decision: a capture starts on the main thread and returns. View rendering and WebKit's completion handlers run on the
main thread, as AppKit and WebKit require. PNG encoding and the file write run off it. While a capture is pending, the
pane shows a pending state, and a second capture of the same pane is refused until it finishes. A program's pending
capture never refuses the user's own capture of that pane, under ADR-14 P15. A capture has a time bound, and its
pending state can be cancelled. A capture that fails or times out posts a status notice that names the pane and the
reason. The notice is non-modal, so it never takes focus. A failed save keeps its alert, since the user chose the file.
Taking a screenshot never moves focus. Amended 2026-11-22; see Decision Log.

Rationale: ADR-08. A full-page snapshot and a large PNG encode take time uniterm does not bound. ADR-07 keeps a failed
capture to that pane.

### Scripts and controllers capture too

Decision: a script or controller can capture a pane or tab of any applet that has the capability, and the browser's full
page. A capture needs an authenticated requester and an explicit, revocable grant under ADR-14 P7. The grant names the
operation, its targets, and a bound under ADR-14 P15. The reply follows ADR-11, and "Where a program's capture command
lives" settles its shape: a held reply that returns a result handle, since a capture only reads. Retained results are
capped per result and per run. A capture behaves as the user's command does, under ADR-15, except for authority.
Amended 2026-11-22; see Decision Log.

Out of scope: a program never copies a capture to the clipboard, since the clipboard-write power writes plain text
only. The ideas file keeps it as "Scripting: write images and other types to the clipboard". External exec drivers
capture under UTERM-055, not here.

Rationale: the user added this to the scope. One capture path serves the user and programs, so the two cannot drift.

### Version skew

Decision: the deploy units are the app, external exec drivers, native controller executables, controller descriptors,
and the controller policy file. The Janet helper ships with the app's side of ScriptWire in the app bundle, so the
two are not skewed. A newer user script on an older app gets an unbound-symbol error.

- Native controllers: a native controller entry opens its own ScriptWire connection from outside the bundle. ScriptWire
  is at 0 under UTERM-063, so the capture calls land in place after UTERM-063 M2, with no new version. A native
  controller built against the earlier calls is refused by name at its first message that changed, and it is rebuilt.
  This was filed as
  [20261122-native-controller-refused-after-scriptwire-change](../bugs/20261122-native-controller-refused-after-scriptwire-change.md),
  which names the conflict with ADR-13. ADR-13's C1 removes the conflict while ScriptWire is at 0. Amended 2026-11-27;
  see Decision Log.

- Exec drivers: this proposal changes no exec frame, and the exec wire stays at 0, so a driver on either side sees no
  difference. UTERM-055 adds exec capture in place at version 0. Amended 2026-11-22; see Decision Log.
- New descriptor, old app: a descriptor that names the capture power is refused at load, as the descriptor reader
  refuses every unknown kind. A controller that needs capture states it, and runs only on an app that knows it. Amended
  2026-11-27; see Decision Log.
- Old descriptor, new app: a descriptor without the capture power gets none. A grant stored before the power existed
  covers none of it, under ADR-14 P10.
- New policy file, old app: once the user approves the capture power, the policy file holds a kind the older app lacks.
  An older uniterm grants nothing from the entry it cannot read, keeps that entry byte for byte, and counts it. Every
  other approval keeps working, per UTERM-067. This is UTERM-004's behavior for every new kind, and UTERM-019 states
  the same direction. Accepted. Amended 2026-11-27; see Decision Log.

### How the terminal captures

Original question:

libghostty v1.4.0 has no call that reads back the rendered frame. It installs its own layer on the view uniterm passes
it, so the AppKit helper will likely capture a blank area. It can read back the screen's text, as the accessibility value
already does. Candidates:

- Read the surface's layer contents. If the layer is IOSurface-backed, copy the IOSurface into a bitmap. Needs a spike
  on the pinned build. Reaches into a layer libghostty owns, so the read stays inside the terminal surface module behind
  a protocol addition, per ADR-01. Leaves undone: a libghostty upgrade can change the layer silently.
  The renderer thread may write the surface while uniterm reads it, so a read can tear unless it locks the surface. An
  occluded or minimized view may hold a stale frame.
- Add a readback call to libghostty as a local patch, beside the three in `ThirdParty/ghostty-patches/`. Draws the
  frame into a caller's buffer on the renderer's terms. Adds patch upkeep on every upgrade.
- The same patch, also sent upstream, so the upkeep ends once a release carries it.
- Render the screen's text and styles into an image in uniterm. Loses images drawn by the terminal, ligatures, and the
  exact font rendering, so it is not a screenshot of what the user sees.
- The terminal and REPL do not adopt the capability. Leaves undone: the most common pane gets no screenshot.

Decision: a local libghostty patch adds a capture call that draws the surface's current frame on the renderer's terms
and lends its pixels to a callback, which copies them. It runs the cell update under the renderer's state mutex before it
draws, so a terminal whose output changed while hidden captures its current cells. It holds the draw mutex while drawing
and while the callback runs, so no swap-chain reuse can tear it. It completes on the render thread through the callback,
so the main thread never waits on the GPU. The patch sits beside the others in `ThirdParty/ghostty-patches/`, and the call
stays inside the terminal surface module behind a protocol addition, per ADR-01. M4 opens by building the patch on the
pinned build and checking that it produces the frame. M4 built it and the check passed. Amended 2026-11-28; see Decision
Log. (autonomous)

- Offering the patch upstream is a separate act that publishes code. It needs the user's go-ahead, and the design does
  not count on the upkeep ending. ADR-01's context notes that Ghostty steers outside embedders to libghostty-vt.
- The pinned source shows why the other routes fall short. libghostty makes the view layer-hosting with its own
  IOSurface layer, so the view draws nothing for `cacheDisplay`. While hidden, it frees its swap chain and skips the cell
  update, so the layer keeps the last frame. The renderer takes no IOSurface lock, so a raw layer read can tear.

Leaves undone: patch upkeep on every libghostty upgrade, until upstream carries an equivalent call.

Rationale: the patch is the only route that gives the current frame for a showing or hidden terminal without tearing
and without blocking the main thread. The public `ghostty_surface_draw` plus a layer read needs no patch. But it still
reads a layer libghostty owns, and it gives a stale frame or an error for a hidden pane. Rendering text from
`read_text` reports success with an image unlike the screen. Converged in 1 pass.

### How a program's capture power relates to browser capture

Original question:

UTERM-019 adds a typed "browser capture" permission for a controller's own browser tabs. It also covers PDF output and
find in page. It has not shipped, so no descriptor names it yet. Candidates:

- One pane capture power covers every applet. UTERM-019 is amended before its M1 ships, since M1 creates the browser
  capture kind. Browser capture then never exists as a separate kind. The amendment says where PDF output and find in
  page go.
- One pane capture power covers every applet, and UTERM-019 M1 ships browser capture first. A grant stored for browser
  capture must not carry over to other applets, under ADR-14 P10, so the user approves the new power again.
- A new pane capture power for every applet besides the browser, and browser capture stays as UTERM-019 defines it.
  Two powers for one operation.
- A per-applet capture power. More review text, finer grants.

Every candidate names the power's bound under ADR-14 P15.

Decision: one pane capture power covers every applet. UTERM-019 is amended in place before its M1 ships, so browser
capture never exists as a separate kind. The amendment moves the browser snapshot under this power and this proposal's
reply shape, and changes UTERM-019's rule that next-events is the only command that waits. `:browser/snapshot` leaves
UTERM-019's capability set, since the host capture takes both the viewport and the full page. PDF output and find in
page stay browser commands under the pane capture power. UTERM-019 M1 has not shipped, so no browser capture kind
exists and no approval needs an edition move. The power joins the descriptor at edition 0 in UTERM-019 M1, with review
text that says no command grants it yet. M5 here moves it to edition 1 with the capture text, and UTERM-019 M4 moves it
to edition 2 with PDF output and find in page. Each move asks an earlier approval again, under ADR-14 P10. Amended
2026-11-29; see Decision Log.
(autonomous)

- The power's bound under ADR-14 P15 is its targets, settled in "Which panes a program may capture", plus the result
  caps per result and per run, one pending capture per pane, and the time bound.

Rationale: one operation gets one kind and one review text, and no stored grant needs approving again. Keeping browser
capture beside a new power gives two kinds for one operation. Shipping browser capture and then dropping it would refuse
every descriptor that names it at load. A per-applet power adds a kind and a descriptor change for every capable applet.
Converged in 1 pass.

### Which panes a program may capture

Original question:

A screenshot reads content the user sees, which can include other programs' panes and the user's own work. One pane can
mix owners. A browser pane holds the user's tabs beside a controller's, and UTERM-019 limits every browser command to
tabs the controller opened. A questions pane holds up to 8 requesters' tabs, with any answer the user has typed so far.
`ControlDispatcher` already refuses a command without authority over the pane. Candidates:

- Panes among the program's targets under ADR-14 P1 to P3, plus owner-level scope where a pane mixes owners. A tab
  capture needs the tab to be the program's own, and a pane capture of a mixed pane is refused.
- Panes among the program's targets, with no tab-level scope. Leaves undone: a controller reads the user's selected
  browser tab and another requester's form, which reopens UTERM-019's settled scope.
- Panes the program targets unattended, and any other pane only after the user confirms each capture. One-use consent
  is the bound.
- Any pane, under the capture power alone, with review text that says so. Names no target bound, against ADR-14 P7 and
  P15.

Decision: every tab whose content or title the image shows must be within the program's tab scope. A tab capture shows
the selected tab. A pane capture also shows every title in the tab bar. The tab scope is the tabs the program opened,
plus the source tab it acts for under ADR-14 P2. A driver's own pane counts as wholly its own, since a driver attaches
to the pane, not a tab. For an applet with no per-tab owners, a pane among the program's targets counts as wholly its
own. Once UTERM-062 gives the viewers per-tab owners, a group pane's tab scope in a viewer is the tabs the program owns.
Amended 2026-11-26; see Decision Log. The terminal has per-tab owners: see "A program's tab scope in a terminal
pane". Amended 2026-11-22; see Decision Log. Only the applet knows its tabs' owners, so the capture capability takes the caller and
applies the rule. (autonomous)

- A capture of the source pane gives a program what no other power gives: the user's visible terminal output, including
  earlier commands' output. The capture power's review text says so.

Rationale: the rule keys on ownership, not on whether a pane mixes owners. A rule keyed on mixing lets a program capture
a pane whose tabs are all the user's, which UTERM-019's settled scope forbids for snapshots. It also refuses a script's
capture of its own source tab. Confirming every capture is the "ask for every effect" pattern ADR-14 rejects. Any pane
under the power alone names no target bound, against ADR-14 P7 and P15. Converged in 1 pass.

### Where a program's capture command lives

Original question:

Everything the program decision borrows from UTERM-019 is scoped to a browser tab: its commands are named per applet
type, its event buffer is per tab, and its handle cap is per tab. A terminal pane has none of these. Candidates:

- A host-level pane command, such as `capture-pane`, that works for every capable applet. The handle lives on the pane.
  One command name, one schema. Remote callers receive no applet events under UTERM-004, and exec drivers get events
  only from the pane they drive. So this candidate names its carrier for the completion event: a new push stream, or a
  host-level next-events buffer. The push stream adds scope: it amends UTERM-004's "remote callers receive no applet
  events" and the exec and remote wires.
- A capture that only reads holds a pending reply under ADR-11, and the reply carries the handle once the PNG is ready.
  No completion event is needed. A capture that also copies to the clipboard has an effect, so it keeps the
  handle-plus-event shape.
- Per-applet commands, such as `:terminal/capture`, each added to that applet's command schema in place, since schemas
  stay at 0.0 under UTERM-063. Amended 2026-11-27; see Decision Log. Each applet then needs its own handle slot and
  event delivery, which the terminal lacks.
- The browser keeps UTERM-019's per-tab snapshot, and every other applet uses a host-level command. Two shapes for one
  operation.

Every candidate rides the existing `command` or `paneCommand` frame, or lands a new frame or call in place at version 0.
See "Version skew". The PNG bytes read back in chunks under a byte type. UTERM-019's "Result encoding" defines that
type, and it has not been built. Amended 2026-11-27; see Decision Log.

Decision: capture is a host-level operation. The host owns the steps "Capture never blocks the main thread" gives it:
the pending state, the time bound, cancel, the one-capture-per-pane rule, and PNG encoding. It calls the applet's
capability with the caller.

- Scripts and descriptor controllers reach it through new ScriptWire calls: capture, read-capture, and discard-capture.
  The Janet helper ships with ScriptWire in the app bundle. A native controller does not; see "Version skew". A capture
  only reads, so its reply holds until the PNG is ready, under ADR-11, and returns a result handle. The bytes read back
  in chunks under the byte type that UTERM-019's "Result encoding" adds. The pending path re-checks authority at
  completion, as `formResult` does, and a result that fails the re-check frees its slot. Amended 2026-11-29; see
  Decision Log.
- External exec drivers capture under UTERM-055, which adds exec frames in place at exec protocol version 0. This proposal adds no exec frame. Amended 2026-11-22; see Decision Log.

Rationale: one host path serves the user and programs, as "Scripts and controllers capture too" requires. Per-applet
commands would copy the host's steps into each applet's schema, and a script that captures any pane would switch on
applet type and schema version. An event stream or buffer is not needed for a command that only reads. A reserved host
applet type would be a special case inside a dispatcher check that keys on the pane's applet. Converged in 1 pass.

### Which commands the user sees

Original question:

A tab capture leaves out the applet's tab bar and toolbar, so a tab and a pane differ in any applet with chrome. The map
viewer has a pin list, and the text viewer has a find bar and a contents sidebar. The terminal hides its tab bar below
two tabs, so a single-tab terminal gives the same image for both. Candidates:

- Four commands for every capable applet: Copy and Save for each of tab and pane, with no hiding rule. A tab and a pane
  may give the same image.
- Two commands, Copy and Save, that capture the pane, plus tab variants only where the applet has a tab bar.
- Tab variants that follow whether the tab bar shows, so a single-tab terminal offers only the pane pair.
- Two commands that capture the tab, with the pane variant in the palette only.

Whichever is chosen, each applet's milestone states what its tab content is.

The browser's full page adds a Copy and a Save of its own under each candidate.

Decision: every capable applet offers four commands with fixed titles: Copy Screenshot and Save Screenshot As… for the
content, and Copy Pane Screenshot and Save Pane Screenshot As… for the applet view. The browser adds Copy Full Page
Screenshot and Save Full Page Screenshot As…. No command hides or changes its title with the tab count or with toggled
chrome. In an applet whose content and view are the same image, both pairs still show. (autonomous)

Rationale: availability never changes with state, and a fixed title keeps the user's App Shortcuts remaps working,
since UTERM-013 binds by title. Every capture a program can take has a user command, as ADR-15 asks. The titles read
correctly in applets that have no tabs. Showing tab variants only with a tab bar would leave the map viewer without a
map-only capture that programs still have. Following the tab bar's visibility would hide the browser's content capture
in a one-tab pane, where the toolbar still differs. Converged in 1 pass.

### What an unselected tab or a hidden pane captures

Original question:

The user always captures the selected tab of a showing pane. A program can name an unselected tab, a pane in a
background window, or a pane whose window is minimized. A web view not in a window may have nothing current to render,
and the terminal may have no current frame. Candidates:

- Capture what the applet can render, and return a structured error that names the reason when it cannot. Each
  applet's milestone records which cases work.
- Refuse every capture that is not of a selected tab in a showing pane.
- A program's capture always takes the pane's selected tab, as the user's command does. A program that wants another tab
  selects it first with the existing select command, under pane control. Leaves undone: in a browser pane that mixes
  owners, that select switches the tab the user is looking at.
- Make the tab show itself before the capture. One call then silently does two operations, a select and a capture.

UTERM-019 M4 requires PDF output of an unselected tab to work or return a structured error, and builds no snapshot. The
answer here should agree with it. A stale frame that reports success is a risk under every candidate. Amended
2026-11-28; see Decision Log.

Decision: an applet captures a target state only when its milestone proved that state. Every other state returns a
structured error that names the reason: an unselected tab, a pane in a background window, or a minimized window's pane.
The applet never tries a render whose result it cannot trust. The reason kinds are append-only names that programs can
switch on. (autonomous)

Rationale: this keeps the terminal patch's hidden-terminal frame where the milestone proves it, agrees with UTERM-019
M4, and never reports a stale frame as success. Refusing every hidden capture would leave that part of the patch with no
caller. A select-first rule rests on a select command that only the browser has. Selecting inside the capture would
give the held reply an effect, which ADR-11 forbids, and it would move what the user sees. Converged in 1 pass.

### How a program saves a file

Original question:

Candidates:

- The program reads the bytes under the handle, and writes them with its own file access. uniterm writes nothing on its
  behalf.
- A `save-screenshot` command shows the user's save panel, as UTERM-049's `save-tabs` does. The user's pick authorizes
  the write. A program-raised panel needs a P15 bound on how often it claims the user's attention.
- Both.

Decision: the program reads the PNG bytes under its result handle and writes them with its own file access, such as a
script granted `fs-write`. uniterm writes nothing on a program's behalf. (autonomous)

Leaves undone: a program without file-write access cannot save a capture. A program's own write shows no Replace
confirmation, which its file-write grant already accepts.

Rationale: the settled read-back already gives a program the bytes, so this adds no contract. A program-raised save
panel would be a new published command. It would need the capture power and the tab-scope check, a P15 bound on how
often it claims the user's attention, and a reply that settles before the write under ADR-11. No caller needs it.
Converged in 1 pass.

### How the map viewer captures

Original question:

`MKMapView` draws its tiles in its own layers, so the AppKit helper may capture blank tiles. Candidates:

- `MKMapSnapshotter` with the view's region, camera, and size, plus the pins drawn over it. Re-renders the map, which
  may fetch tiles over the network and fail offline. Its image can differ from the screen, and it needs its own pin
  drawing.
- AppKit view capture, if a check shows it renders the tiles on the oldest supported macOS.
- The map viewer does not adopt the capability.

The pin list is plain AppKit and captures through the helper either way.

Decision: M3 opens by checking the AppKit view-capture helper on the map view, on macOS 26. If it renders the tiles,
the map captures through it. If not, the map captures through `MKMapSnapshotter` with the view's region, camera, size,
and configuration. Either way, the pins come from the live marker views, drawn over the image at their converted points
with the AppKit helper, so no second pin renderer exists. A map whose tiles failed to load returns a structured error.
The pin list captures through the helper. M3 ran the check: the helper renders the tiles, so the snapshotter route is
not built. Amended 2026-11-28; see Decision Log. (autonomous)

Rationale: the view capture is exact, current, and works offline when it renders the tiles. The snapshotter is the
route when it does not. Reusing the live marker views keeps a later marker style change in every screenshot. uniterm
supports macOS 26 only, so the check runs once. Converged in 1 pass.

### Output scale, name, and place

Original question:

- Scale: the window's backing scale, so a Retina screen gives a 2x image, or always 1x.
- Default file name: the pane's title with a timestamp, as macOS screenshots are named, or a fixed name.
- Default folder: the system screenshot folder, the last folder used, or Desktop.

Decision: (autonomous)

- Scale: the window's backing scale, so a Retina screen gives a 2x image. The PNG records its density, 144 dpi at 2x,
  as macOS screenshots do, so it pastes at its on-screen size.
- Name: the captured title plus a timestamp, such as "user@host - ~-src 2026-11-22 at 10.15.30.png". A tab capture uses
  the tab's title, a pane capture the pane's, and a full-page capture the page's. The title is made safe for a file
  name: `/` and `:` are replaced, control characters are stripped, leading dots are dropped, and the length is capped in
  bytes with room for the timestamp and `.png`. An empty title falls back to the applet's name.
- Folder: the system screenshot folder, read from the `location` key of the `com.apple.screencapture` preferences
  domain. A missing value, a `~` path that does not expand to a folder, or a folder that no longer exists falls back to
  Desktop. The `target` key, which macOS uses for Save to Clipboard, is ignored.

Rationale: backing scale is what every route produces with no extra step, and it keeps terminal text sharp. A 1x image
would add a lossy downsample to every route. The title makes a file easy to find later, and the timestamp keeps a
second save from landing on a Replace prompt. The screenshot folder follows a setting the user made in Screenshot.app,
where their other screenshots already go. AppKit's last-used folder would carry hidden state over from an unrelated
save, such as a GeoJSON file in a project folder. A remembered screenshot folder would add a persisted path that can go
stale. Converged in 1 pass.

### A default shortcut

Original question:

Candidates: no default key, reached through the menu and palette and bindable in App Shortcuts, as UTERM-049's Save
Tabs As is. Or a window key under ADR-04, reserved so no page or terminal can take it. A key reserved for every pane
takes it from every web page and terminal program.

Decision: no default key. The menu and the palette reach the screenshot commands, and the user binds a key by title in
App Shortcuts, which UTERM-013 lets win. (autonomous)

Leaves undone: keyboard users reach the commands through the palette or a remap.

Rationale: the window offers an enabled menu item's key to the menu before any view sees it, so any default key would
be taken from every web page and terminal program in a capable pane. A reserved key would also do nothing in a pane
that cannot capture, and still never reach the view. macOS already claims the usual screenshot keys. UTERM-049's Save
Tabs As sets the same precedent. Converged in 1 pass.

### A program's tab scope in a terminal pane

Original question: the terminal adopts `TabOpening` but not `CallerOwning`, and programs open terminal tabs with no
owner recorded. Under "an applet without per-tab owners counts as wholly its own", a script in tab 1 could capture the
user's sibling tab 2, such as an ssh session. Should the terminal record per-tab owners, keep pane-wide reach and state
it, or allow only the selected source tab?

Decision: the terminal records each tab's owner: the run that opened it, or the user. It adopts `CallerOwning`, so the
first tab of a terminal pane a controller's layout opened is the controller's, and a grant's end releases its tabs. The
source tab comes from the tab whose session the binding's root belongs to. The only binding is the one a program's
ancestry finds, since UTERM-069 removed the grant of a named pane. A program that runs in no uniterm tab is an external
program, which has no source tab. The terminal's session start already names
its tab, and the host keeps that tab beside the root it records for the pane. The capture capability's caller carries
the source tab. A capture then follows the tab-scope rule, so a sibling user tab is refused. The REPL has one fixed tab,
so it records nothing new and its one tab is its pane. (autonomous) Amended 2026-11-28; see Decision Log.

Leaves undone: a terminal pane the user enables for a controller holds only the user's tabs, so the controller cannot
capture it. The browser behaves the same way. A user who wants a controller to screenshot a terminal runs the program
from that tab.

Rationale: this is the only option that meets the settled tab scope: the tabs a program opened plus its source tab.
It follows the browser's owner pattern. Stating pane-wide reach in review text would keep a read of the user's ssh
session. Allowing only the selected source tab refuses the program's own tabs and keys on tab count. Converged in 1
pass.

### What a program's capture shows the user

Original question: a capture that fails or times out raises a notice and a pending state on the pane, and a program's
capture behaves as the user's. Programs get structured errors by design, so a retrying controller could raise a notice
per attempt. Should a program's capture show nothing, show only the pending state, or show both under a bound?

Decision: (autonomous)

- A refusal decided before the capture starts goes in the reply only, as every program refusal does today. That covers
  authority, tab scope, and the target states an applet did not prove. Nothing is pending, so nothing shows.
- A capture that runs shows the same pending state and cancel as the user's.
- Its failure posts the user's notice, naming the pane and the requester, under the program's own status source, so the
  bar labels it with the program and the per-source budget of UTERM-047 counts it. A run posts at most one
  capture-failure notice per pane. Later failures in that run go in their replies only, under ADR-14 P15. Amended
  2026-11-29; see Decision Log.

Rationale: one behavior per action, as ADR-15 asks, with the attention bound P15 requires. Hiding a program's capture
would leave the user no way to cancel it, and would hide a read of the user's pane. Withholding only the failure would
make what the user sees depend on who asked. Converged in 1 pass.

### What a program's capture shows of a file the program may not read

Original question:

The tab-scope rule in "Which panes a program may capture" counts a program's source tab as its own. It checks no file
read scope. An applet that shows a user-opened file can therefore hand a program, in pixels, what its own contract
withholds. Filed as
[20261122-capture-bypasses-image-viewer-read-scope](../bugs/20261122-capture-bypasses-image-viewer-read-scope.md).

Two applets state such a contract in code:

- The image viewer's replies and events carry an image's path only when the caller's scope holds both the source and
  the image's real path. A script in the image viewer pane, holding the capture power and no path-read power, could
  capture the user's image.
- The map viewer's `pin-selected` event gives a pin from the user's file only its source, and no ID, coordinate, or
  other value from the file. A capture of the map pane shows those pins at their positions, and the pin list shows
  their names.

The text viewer and the data viewer also show user-opened files. Neither states a withholding contract today.

UTERM-055 gives exec drivers a caller with no read scope, so whatever this question settles applies to drivers as
written. UTERM-055 M1 waits for it.

Candidates:

- A capture is refused with a named reason when the image would show a file the caller's read scope does not hold, as
  the viewer's replies withhold its path. The reason joins the append-only reason kinds.
- The capture power's review text states that a capture reads whatever a pane shows, including files the program may
  not read. The image viewer's and the map viewer's contracts narrow to paths, listings, and event values. Leaves
  undone: a program granted capture reads every user-opened file in its source pane.

Sub-questions that follow from the first candidate:

- Which applets the rule covers: the image viewer, the text viewer's plain text, PDF, and Markdown, the data viewer, and
  the map viewer's file layer.
- For the map viewer: whether the capture is refused while the file layer shows, or the file layer and its pin list
  rows are left out of the image.
- Once UTERM-062 gives the viewers tabs: whether a pane capture's tab bar shows the titles of tabs whose files the
  caller may not read. UTERM-062 checks read scope per tab for titles, so a title the caller may not read is withheld
  everywhere else.

Decision: a capture never shows a file the caller may not read. Where the pane's content is such a file, or the image
shows its extent, the capture is refused with a named reason. The user chose this on 2026-11-26, over refusing every
such capture and over allowing it with review text that says so. The user chose on 2026-11-29 to refuse the map's
capture, since the map's region shows the file's extent. Amended 2026-11-29; see Decision Log.

**Decided by:** user, 2026-11-29

- The image viewer, the text viewer's plain text, PDF, and Markdown, and the data viewer refuse a capture whose content
  is a user-opened file outside the caller's read scope. The reason joins the append-only reason kinds.
- The map viewer refuses a capture, tab or pane, with `outside-read-scope` when the map shows a file the caller may not
  read. The user chose on 2026-11-29 to refuse the capture, since the map's region shows the file's extent. A map with
  no file, or one the caller may read, captures as before, with the program's own pins.
- Once UTERM-062 gives the viewers tabs, a pane capture's tab bar shows no title for a tab whose file the caller may not
  read, as UTERM-062 withholds that title everywhere else.
- The check uses the caller's read scope, the same one the viewer's replies and events use, so a capture and a reply
  never disagree about what a program may see. An exec driver's caller holds no read scope, so it applies to drivers
  as written.

Rationale: uniterm already promises that a program learns nothing about a user's file outside its read scope. A capture
that hands over the pixels would break that promise for any program with the capture power. Leaving out only the
unreadable part keeps the useful captures: a script that adds its own pins to a map with no file, or with a file it may
read, can still capture them. Refusing every capture would lose that case. Allowing it would shrink the promise to paths and names, and every file
the user opens in a granted pane would reach the program.

## Design Decisions (Open)

None.

## Risks

- **A capture saves a blank or partial image and reports success** — likelihood: medium, impact: medium.
  Mitigation: capture is opt-in per applet, and each applet's milestone checks its image against what is on screen,
  including web, map, and Metal content.
- **The terminal route depends on libghostty's internals** — likelihood: high, impact: medium.
  Mitigation: M4 opens by building the capture patch on the pinned build and checking its frame. On an upgrade, the
  failure mode is a patch that no longer applies, which the build catches. The call stays behind the terminal surface
  protocol under ADR-01, so an upgrade breaks only that module, and a test catches a blank capture.
- **A program reads the user's screen content** — likelihood: medium, impact: high.
  Mitigation: a capture needs its own grant under ADR-14 P7 and P8, and review text that says it reads what a pane shows.
  "Which panes a program may capture" settles the targets.
- **A program reads a sibling terminal tab** — likelihood: medium, impact: high.
  Mitigation: the terminal records each tab's owner, and a capture follows the tab-scope rule. See "A program's tab
  scope in a terminal pane".
- **An older uniterm does not honor the capture approval** — likelihood: low, impact: low.
  Accepted: an older app grants nothing from the entry for a kind it lacks, keeps that entry byte for byte, and counts
  it. Every other approval keeps working, per UTERM-067. This is UTERM-004's behavior for every new kind. See "Version
  skew". Amended 2026-11-27; see Decision Log.
- **A native controller stops connecting after the capture calls ship** — likelihood: medium, impact: medium.
  Accepted: ScriptWire is at 0, so a native controller built against the earlier calls is refused by name and rebuilt.
  See "Version skew". Amended 2026-11-27; see Decision Log.
- **The capture error's reason kinds become published names** — likelihood: high, impact: low.
  Mitigation: programs switch on them, so they are append-only, and a test pins every existing name. A renamed reason
  is a new name beside the old one.
- **A huge page or pane exhausts memory** — likelihood: low, impact: high.
  Mitigation: the pixel area is clamped before rendering, by the clamp M2 built, and results are capped per result and
  per run. Amended 2026-11-28; see Decision Log.
- **The capture power becomes a published name** — likelihood: high, impact: low.
  Mitigation: the power carries an internal edition, as UTERM-063 gives every power. See "Version skew".
- **Copy Screenshot replaces what the clipboard held** — likelihood: medium, impact: low.
  Accepted: Copy Screenshot is an explicit user command, as every Copy is. Programs never copy a capture.
- **The browser and program milestones rest on UTERM-019, which has built nothing** — likelihood: high, impact: medium.
  Mitigation: the handles and the byte type are UTERM-019's. M2 builds the full-page route and its clamp, and UTERM-019
  builds neither. M5 waits for UTERM-019 M3 and its byte type. Amended 2026-11-28; see Decision Log.
- **The program decisions rest on ADR-15, which is proposed** — likelihood: medium, impact: medium.
  Mitigation: a capture's authority stays under ADR-14, which is accepted. Only the rule that a program's capture behaves
  as the user's rests on ADR-15. If ADR-15 changes, that decision is revisited before M5.
- **Parsing the WebKit-made PDF in the app is a parser in the host's process** — likelihood: low, impact: medium.
  Mitigation: the PDF comes from WebKit for a rect the clamp already cut, not from a user file. The size is checked
  against the clamp before any bitmap exists, and the rasterize runs on a detached task.
- **A stale frame reports success** — likelihood: medium, impact: medium.
  Mitigation: an occluded or minimized web view or terminal can hold its last frame. Each applet's milestone checks a
  capture of a hidden or minimized pane, and "What an unselected tab or a hidden pane captures" settles the behavior.

## Milestones

### M1: Capture contract, copy, and save

**Status:** DONE

Amended 2026-11-28; see Decision Log.

- An applet without the capability has its four screenshot commands disabled in the menu and in the palette
- Copy Screenshot puts a PNG on the pasteboard, and a test checks it through an injected private pasteboard, never the
  general one
- Save Screenshot As… writes a PNG atomically, off the main thread, and a failed write alerts and keeps the earlier file
- Replacing an existing file keeps its permissions, and two saves to one path at once each report their own result,
  including when neither found a file there
- A completion that arrives after the time bound or a cancel is dropped, and never reaches the pasteboard, a file, or a
  later capture's result
- A capture of a hidden or minimized pane returns a current frame or a structured error, never a stale frame as success.
  The test changes the content after a first capture, then hides the pane, so a stale frame would fail it
- A pane capture leaves out the host's gutter, focus border, badges, and exec strip
- A pending capture shows its state, refuses a second capture of the same pane, and never moves focus
- The pending state never appears in the captured image
- A capture past its time bound fails with a non-modal status notice, and the user can cancel a pending capture
- When two copies overlap, the clipboard holds the image of the Copy the user ran last
- The image viewer, text viewer's plain text and PDF, data viewer, and questions applet capture, and each image matches
  what is on screen
- Each applet's check names its capture route, and the image viewer's names how its layer tiles render
- Each applet's check states what its tab content is
- Every capable applet offers the four screenshot commands with their fixed titles, whatever its tab count or chrome.
  The check names each command's menu, and each title matches what App Shortcuts binds
- A saved PNG at 2x records 144 dpi and pastes at its on-screen size
- The default file name is made safe from a title with `/`, `:`, control characters, a leading dot, an over-long title,
  and an empty title
- The save panel opens in the system screenshot folder, and falls back to Desktop when that value is unset, a `~` path,
  or a missing folder
- A capture of a target state the applet's check did not prove returns a structured error that names the reason
- Save captures the image when the command runs, and time spent in the save panel never counts toward the time bound
- Putting a large PNG on the pasteboard stays within 100 ms on the main thread. ADR-08 sets no number, so the test
  names this one
- The user takes a screenshot of each of those applets in the real app and confirms the images

**As built:**

- The capture contract is an optional `PaneCapturing` protocol in AppletKit, found with `as?`. A request names the
  target (tab or pane), the caller with its source tab, an optional tab, the pane's state as the host sees it, and the
  window's scale. It completes once through a closure, so WebKit's later completion fits it. M2 adds the full-page target
  beside the two.
- The host owns the rest in one `ScreenshotService`, shared by every window through the command registry. It holds the
  pending state, one capture per pane, a sequence number that drops a late result, a 10 second time bound that covers
  the capture and the PNG encode, cancel, and the clipboard's order. The save panel, clock, pasteboard, file write,
  folder reader, and alert are injected. The bound is internal and has no setting. See the Decision Log.
- The pending state is a pill with a Cancel button, drawn by the host as a sibling above the applet view, so no capture
  holds it. Cancel never takes the keyboard focus. A time-out or failure posts a warning to the status bar that names the
  pane and the reason. A cancel posts nothing.
- The commands are four uniterm-owned pane commands in File, section 1, beside the applets' Save As. Each is available
  when the pane's applet adopts the capability, and the palette shows the rest disabled. They have no default key.
- Nine reason names were published and pinned by a test, including `unselected-tab`, `pane-hidden`, `window-minimized`,
  `unsupported-content`, `timed-out`, and `cancelled`. M2 appended a tenth, `page-blocked`, M3 an eleventh,
  `tiles-unavailable`, M4 a twelfth, `outside-tab-scope`, and the row's review a thirteenth, `unknown-tab`. The image,
  text, data, and questions applets prove only a showing pane's selected tab. A hidden or minimized pane, and a tab that
  is not selected, return a reason. A tab the applet does not have returns `unknown-tab`, in every applet. No applet
  reads a frame it kept. A bitmap's size rule lives in one AppletKit helper, `BitmapContext`, which every capture draw
  uses. The `unsupported-content` message reads "the pane's content cannot be captured that way." Amended 2026-11-28; see
  Decision Log.
- The save uses the shared `AtomicFile.FileReplacement`, which the map viewer's Save As now calls too. It keeps the
  replaced file's permissions. Two writes to one new path both succeed, and the later swap remains. Its temporary name
  is a short fixed prefix and a UUID. The map viewer's earlier write built it from the target's name and failed on a
  name near the 255-byte limit, so that flaw is gone there too.
- A Copy or Save that works posts an info message to the status bar. A Copy that finishes while a later Copy still runs
  waits, and writes if the later one ends without writing.
- A capture draws on the main thread, up to 50 million pixels, and the 10 second bound cannot interrupt a draw that
  has begun. The cap keeps one draw near 200 MB. It is a residual, not a fix.
- The PNG records 144 dpi at 2x, read back from its `pHYs` chunk in a test. Names, folder, and fallbacks follow the
  decision. The folder reads the system's `location` through an injected reader, and no test reads it.
- Routes and tab content per applet:
  - Image viewer: the pane is one view with no chrome, so tab and pane are the same image. Its image and tiles are raw
    layers that `cacheDisplay` leaves out, as a test shows, so a pane with an image renders the layer tree. A pane with a
    message renders the view hierarchy.
  - Text viewer: the tab is the document area without the find bar and the sidebar. Plain, RTF, and Word text render
    through the view hierarchy. PDFKit leaves its pages blank under `cacheDisplay`, as a test shows, so each visible page is
    drawn over the view from the page. A selection or find highlight is the view's overlay and the page covers it.
    Markdown captures through the browser's viewport route. Amended 2026-11-28; see Decision Log.
  - Data viewer: the tab is the table, or the area under the header while a message shows. The pane adds the file row,
    the filter, the find strip, and the sheet picker.
  - Questions: the tab is the selected form with its typed answers. The pane adds the tab bar.
- The host maps a minimized window and a hidden view to the two states and the applets refuse both. The unit tests cover
  the refusal. A UI test added on 2026-12-06 covers part of it in the real app.
  `ScriptRunUITests/testAScriptCapturesItsTerminalInAMinimizedWindowAndAViewerIsRefused`
  clicks the window's minimize button. Its script captures a text viewer pane until the capture is refused, then
  captures its own terminal tab. It covers a terminal and a text viewer only. It cannot catch a viewer capture that
  succeeds for a moment after the window has minimized. A browser, a map, and the other viewers in a minimized window
  are not proved in the real app.
- Each of the four applets has a capture test class that reads pixels. One UI test saves through a DEBUG save panel hook.
  Copy runs in no UI test, so no test touches the developer's clipboard.
- The check that a user takes a screenshot of each applet in the real app is left to the user.
- On 2026-12-07 user28 reviewed the screenshots of `uterm-054-m1-captures-beside-their-panes`, taken on "File the
  accessibility stall under a page's dialog" with 7 uncommitted files, and they look right.

### M2: Browser

**Status:** DONE

Amended 2026-11-28; see Decision Log.

- A tab and a pane screenshot capture the viewport through `takeSnapshot`, and the pane's tab bar and toolbar appear in
  the pane capture only
- The full-page command captures the whole document through the route this milestone builds, and a page past the clamp
  gets a clamped image or a structured error. The check names whether the clamp crops, scales, or refuses
- The full-page route renders known off-screen content, including fixed, transformed, and canvas layers, on macOS 26.
  `takeSnapshot` does not, so full-page images come from rasterized PDF output
- A page with a huge content size cannot force a bitmap past the clamp on pixel area
- A user capture and a program capture of one browser pane at the same time each return their own image. M2 proves this
  through the applet's capture with a fixture program caller. The host's per-pane rule for a program's capture is M5's
- A clamped image tells the user it was cut or scaled, and never reports a plain success. The check runs at 2x, where a
  page reaches the clamp at half the length
- A capture while the error page shows gives the image the screen shows. A capture while a page dialog waits returns the
  structured reason `page-blocked`, since WebKit's snapshot of that page does not finish until the dialog is answered
- A tab that has loaded nothing returns the structured reason `no-content` for every target
- A WebKit snapshot that never completes ends at the time bound, and a later capture of the pane works
- A capture of a hidden or minimized browser pane returns a current frame or a structured error
- The text viewer's Markdown, which renders in a web view, captures through the same route
- The user takes a viewport and a full-page screenshot of a long page in the real app and confirms both

**As built:**

- The route lives in `WebPageCapture` in the browser module, and the Markdown viewer calls the same type. The viewport
  comes from `takeSnapshot`. Each WebKit step is a closure, so a test stands in for a snapshot that never completes. See
  the Decision Log.
- The full-page route reads the content size in a named content world, asks WebKit for a PDF of that rect, and
  rasterizes the PDF on a detached task, so the main thread never draws a large page. A spike on macOS 26 showed
  `takeSnapshot` with a rect past the viewport returns the visible part and leaves the rest blank. The PDF route drew the
  fixed square once at the top, the transformed square, the canvas, and the last section, each where the page puts it.
- The clamp crops to the top left and never scales or refuses. The limits are the view capture's 50 million pixels and a
  side limit of 16 384 pixels, which stops a very wide page from passing the area limit as a one pixel sliver. A page
  that cannot hold one row is refused with `too-large`. A size the page reports that is not a number is refused with
  `render-failed`. The image carries an `isClamped` flag, and the window posts a warning, not an info message, when it is
  set. At 2x a 600 by 3000 point page reaches a 2 million pixel limit at 1666 pixels, and at 1x it fits whole.
- The tab capture is the web view's area with the error page drawn over it. The pane capture is the whole view, with the
  toolbar and tab bar from the view capture and the page from the snapshot. The error page and the views are drawn
  before WebKit starts, and composited over the snapshot when it lands, so one image never mixes two moments. A
  full-page request while the error page shows returns the tab capture, since the document is not what the screen shows.
- WebKit's snapshot of a page that waits on its own dialog never completes until the dialog is answered, which a spike
  showed. The capture returns `page-blocked` at once instead of running out the time bound. This is a tenth published
  reason name, appended to the pinned list.
- WebKit fails a snapshot of a tab that has loaded nothing, so every target returns `no-content` for a tab whose web view
  has no URL.
- Markdown draws the snapshot of its web view over the view capture of the document area, or of the whole pane when the
  target is the pane. It returns `no-content` until the page has rendered, and it takes no full page. A full-page request
  to any applet but the browser returns `unsupported-content`, through the shared refusal.
- The window offers Copy Full Page Screenshot and Save Full Page Screenshot As… in File, section 1, only for an applet
  that says it takes a full page. Neither has a default key.
- The one check that crosses into M5 is the program's side: M2 proves that two overlapping captures of one pane, one with
  a fixture program caller, each return their own image. The per-pane refusal rule belongs to M5.
- UI test: `BrowserUITests/testTheFileMenuOffersFullPageScreenshotsForABrowserOnly` checks the menu in the real app. The
  check that the user takes a viewport and a full-page screenshot of a long page in the real app is left to the user.
- On 2026-12-07 user28 ran the hand check `uterm-054-m2-long-page-screenshots` on "Record user28's hand-check results",
  in the Debug build on macOS 26.7.3, and it passed. Every expected item showed. The tester asked that the save panel
  remember the last folder instead of starting at the Desktop each time.

### M3: Map viewer

**Status:** DONE

Amended 2026-11-28; see Decision Log.

- The view-capture check on the map view is recorded, and the route it picks shows the tiles and pins as the screen
  does
- The pins in a capture come from the live marker views, and a map whose tiles failed to load returns a structured
  error
- The pin list appears in the pane capture
- A capture of a hidden or minimized map pane returns a current frame or a structured error

**As built:**

- The check ran on macOS 26 with tiles loading. `cacheDisplay` on the map view drew MapKit's own content, and the image
  matched a render of the view's layer tree pixel for pixel, with the tile colors in it. So the route is the AppKit
  view capture. `MKMapSnapshotter` is not used, and the capture fetches no tile of its own. Tests use a map overlay as
  MapKit's drawing, so none needs the network.
- The same check showed that the map's drawing leaves out its annotation views. A second check in a window that was
  ordered front and displayed showed the same, so no marker is in the base image and none is drawn twice. The capture
  draws each visible live marker view over the map image at its converted point, through the same view capture. A
  marker that is hidden or has no alpha is left out, and a marker that fails to draw fails the capture with that
  reason.
- The place search and the failed-file box are ordinary subviews, so the pane's base image holds them. They are drawn
  again only over the part a marker sits under, so a marker never covers them and nothing else is drawn twice.
- The tab is the map alone. The pane is the whole view, which adds the pin list, the place search, and the box that
  explains a failed file.
- A map whose tiles failed to load returns the reason `tiles-unavailable`, the eleventh published name. It is pinned in
  the reason-names test. The failure clears with the next successful load, as the status bar's warning does. A map
  still loading captures what the screen shows.
- A hidden or minimized pane, an unselected tab, a tab the map does not have, and a full page request are refused through
  the shared refusal. The map keeps no frame. Amended 2026-11-28; see Decision Log.
- Tests: `MapCaptureTests` reads pixels. Every test that captures swaps in a controlled delegate, so no tile outcome
  from the network reaches the applet. A solid overlay blanks the base map in the pin tests, so only a marker view can
  put the accent in the image. The tests cover MapKit's drawing in both targets, a marker at its place in both, a
  marker under the failed-file box, the pin list in the pane and not the tab, the refused states, and MapKit's own
  failed-load delegate call with a fake error. No UI test was added, since a tile check needs the network.
- The check that the user takes a screenshot of the map and its pins in the real app, with tiles, is left to the user.
- On 2026-12-07 user28 ran the hand check `uterm-054-m3-map-offline-notice` on "Record user28's hand-check results", in
  the Debug build on macOS 26.7.3, and it passed.
- On 2026-12-07 user28 ran the hand check `uterm-054-m3-map-real-tiles-pins` on "Record user28's hand-check results", in
  the Debug build on macOS 26.7.3, and it passed.

### M4: Terminal and REPL

**Status:** DONE

Amended 2026-11-28; see Decision Log.

- The capture patch builds on the pinned libghostty and draws the surface's current frame. If it cannot, the result is
  recorded in the Decision Log and the route goes back to the user before any other route is built
- The capture call returns before the frame completes, and the frame arrives through the render-thread callback
- A capture taken while the terminal redraws shows no tearing. The test proves that a frame is built from one whole
  redraw. The draw lock that keeps a later draw off the frame being read is structural, and no test forces a concurrent
  draw, since the render thread runs the message and the draw one after the other
- A capture of a hidden or minimized terminal returns a current frame or a structured error
- A terminal capture matches what is on screen, including colors and a terminal-drawn image, and a test catches a blank
  capture
- No libghostty type appears outside the terminal surface module
- The REPL captures through the same route
- The terminal records each tab's owner, and a script's capture of a sibling user tab is refused. M4 proves this through
  the applet's capture with a fixture program caller. M5 proves it through ScriptWire
- A script's capture of its source tab works after the user switches tabs, and a root whose tab closed or whose session
  was replaced maps to no tab. M4 proves the capture through the applet with a fixture caller, and the root's mapping
  through the host
- A controller captures the first tab of a terminal pane its layout opened. M4 proves it through the applet's adoption of
  that tab, which the host calls on the layout path. M5 proves the capture through ScriptWire
- A pane of any owning applet that a program opens with open-pane starts with its first tab owned by that program,
  through the shared open-pane path, which closes `20261122-script-open-pane-leaves-first-tab-unowned`
- A tab a program opens in a terminal through the generic tab open is owned by that program, since the host carries
  the program's caller into the terminal's owner record
- The source tab comes from the tab the terminal's session start reports, kept beside the session root
- A change of the terminal pane's control ends the tab ownership it recorded, and a later capture of those tabs is
  refused
- A user capture and a program capture of one terminal at the same time each return their own frame. M4 proves this
  through the applet's capture with a fixture program caller. The host's per-pane rule for a program's capture is M5's

**As built:**

- The patch is `004-capture-frame.patch`. A new call, `ghostty_surface_capture_frame`, queues a message to the render
  thread and returns. The render thread brings the cells up to date under the state mutex, draws a synchronous frame into
  the swap chain, and calls back with the frame's IOSurface pixels while it still holds the draw mutex. The callback
  copies them and returns. A hidden surface has no swap chain, so one is rebuilt for the draw and released again. A
  surface with no size reports `empty`. The callback also receives the color space the surface is tagged with, which the
  copy uses for the image, and a surface with no tag fails the capture. The call returns false when the queue is full, and then no callback comes. The
  build applies it on the pinned source, offline.
- The session protocol gained `captureFrame`, with a default that reports `unsupported`, so a fake session needs no change.
  The libghostty session keeps its pending captures in a ledger keyed by a token that rides through the C callback, so no
  Swift object crosses the boundary. A session that closes fails what is still pending after libghostty has freed the
  surface. The copy builds an image from the BGRA bytes in the surface's own color space, checked by a test with a color that
  shifts between sRGB and Display P3. It refuses a frame past 50 million pixels, the view capture's cap, which is about
  200 MB and is checked before any byte is copied. The copy runs while the render thread holds its draw lock.
- A test with a real session proves the frame: a red screen, blue cells, and a Kitty graphics image of green each show in
  the area the grid says, at the view's size in pixels. The tearing test alternates two full screens as fast as the child
  can and reads sixty frames, each of one color down its right side. It proves that each frame is one whole redraw. It
  cannot fail on the draw lock, since no draw overlaps the copy, so the lock is structural and untested. The hidden test turns the screen blue after the view is hidden and the renderer told it is occluded, and the
  frame is blue and holds no red. Two captures at once each get a complete frame, and a capture pending when the session
  closes completes once.
- The terminal proves every state the decision on unselected and hidden panes names. An unselected tab, a pane in a
  background window, and a minimized window each ask the session for a fresh frame, since the draw does not depend on the
  view being on screen. The applet tests prove only that the states are not refused. The UI test
  `ScriptRunUITests/testAScriptCapturesItsTerminalInAMinimizedWindowAndAViewerIsRefused`, added on 2026-12-06,
  captures a terminal tab of a minimized window in the real app.
  The pane target of an unselected tab is refused as `unselected-tab`, since the tab bar and chrome would belong to
  another tab. A tab the terminal does not have is refused as `unknown-tab`. The terminal and the REPL map a session's
  frame failure through one shared function in the `TerminalCapture` target, and share the call that draws the frame and
  drops it when the session changed meanwhile. Amended 2026-11-28; see Decision Log.
- The tab is the selected session's frame alone. The pane is the view capture of the whole applet with the frame placed
  over the terminal's area and the link preview drawn again above it. A tab that waits for its command, or has no
  session, captures what the pane shows. The shared helper that places a frame over a view is in AppletKit, and the REPL
  uses it too.
- The REPL's tab and pane are one image: the terminal, with the strip under it when the helper has ended or is suspended.
  It records no owner and counts as one tab for every caller.
- Tab owners follow the browser's pattern. The terminal adopts `CallerOwning`, so the host's layout path and the shared
  open-pane path give a program the first tab. The generic tab open now takes the caller, and the script open-tab call
  passes the connection's grant. An owner ends with its grant, its tab, and a new generation of the pane's control.
- The tab-scope rule is a small AppletKit protocol that the applet owns, `TabScoping`: the tabs the caller owns plus its
  source tab. The capture applies it before it draws, to every tab whose content or title the image shows. A pane of two or
  more tabs shows every title, so all of them must be in scope. The pane check runs again when the frame lands, against
  the tabs then, since a tab that opens meanwhile shows its title in the bar. A refusal is the twelfth published reason,
  `outside-tab-scope`, pinned in the reason-names test. The caller's source tab is optional, so an external program has
  none and reaches only the tabs it opened. The host gained a lookup of a session root's tab in its pane, which maps a
  root that never started, a root of another pane, an ended session, and a tab closed with no report to no tab.
- `20261122-script-open-pane-leaves-first-tab-unowned` was fixed before this milestone. The terminal now takes part in that
  path through its adoption.
- UI test: `TerminalUITests/testTheFileMenuOffersTheScreenshotCommandsForATerminal` checks the four File menu items in the
  real app. A screenshot of a terminal in the real app, in Light and in Dark, is left to the user. uniterm has no
  setting for the user's own colors or fonts. A terminal tab in a minimized window is captured by the UI test named
  above.
- The project has no `test-cost` target, so no test cost was measured.

### M5: Scripts and controllers

**Status:** DONE

Amended 2026-11-29; see Decision Log.

Waits for UTERM-019 M3, which builds handles and read-result, and for the byte type that UTERM-019's "Result encoding"
adds.

- A user's cancel, a time-out, or a revocation of a program's pending capture fails its pending reply or frees its
  handle with a structured error, under ADR-11
- A capture without the capture grant returns a structured error that names the power
- A capture whose image would show a tab outside the program's tab scope, including a title in the tab bar, is refused
  with `outside-tab-scope`, for a terminal's tabs and for the browser's. A script's capture of its own source tab works,
  and a controller's capture of the first tab of a terminal pane its layout opened works. The call takes the source tab
  from the host's lookup of the session root, which maps an external program to none. The browser adopts `TabScoping`
  for this refusal to hold, since M5 asks the applet and never switches on a type. Amended 2026-11-28; see Decision Log
- The ScriptWire capture call is tested for each source kind. A tab source captures its source tab. An external program
  is refused a tab outside the tabs it opened, including the tab its origin names. UTERM-069 M1 built the applet-level
  half of this check, `CaptureCaller` and `TabScoping` for each kind, and the host's `captureCaller` for a script's
  caller. ScriptWire has no pane source, since an exec driver does not speak it, so a pane source's capture is tested
  with UTERM-055 M1's exec frames. Amended 2026-11-29; see Decision Log
- A script without read access to the user's photo in its image viewer pane gets a named refusal, not the image. The
  same holds for a user-opened file in the text viewer and the data viewer
- A script without read access to the map's file is refused with `outside-read-scope`. A map with no file still captures
  the script's own pins. Amended 2026-11-29; see Decision Log
- A capture and the viewer's replies agree on what the caller may see, through the same read scope
- A capture's ScriptWire reply holds until the PNG is ready and returns a handle, and its PNG reads back in chunks
- A pending capture that fails the authority re-check at completion frees its slot
- A program's pending capture never refuses the user's own capture of that pane
- Retained results are capped per result and per run, and a result over its cap is refused
- The structured error's reason kinds are append-only, and a test pins every existing name
- A program's capture of a pane outside its allowed targets is refused
- Pane close and run end free a completed capture result that was never read, under ADR-11
- A program's reply says when its image was clamped
- The descriptor format gains the capture kind, unless UTERM-019 M1 added it at edition 0. This milestone moves it to
  edition 1, and its review text names what a capture of the source pane reveals and nothing about PDF output or find in
  page. An approval made at edition 0 asks again. UTERM-019 M4 moves it to edition 2 with PDF output and find in page.
  The kind also leaves the set of kinds the window gives no command power, so a program that holds it can capture.
  Amended 2026-11-29; see Decision Log.
- A program never captures a questions pane. The pane is not one a program controls, so a capture that names it is
  refused as a place the program may not reach, and the applet's tab scope for any program is empty, so a direct call
  is refused with `outside-tab-scope`. Amended 2026-11-29; see Decision Log
- A refusal before the capture starts shows nothing to the user
- A program's running capture shows the pending state and can be cancelled
- A controller retrying a failing capture posts at most one notice per pane per run, names itself in it, and each reply
  carries the error
- A pane capture (`"of":"pane"`) names a pane and no tab, and one that names a tab is refused by name. A content or
  full-page capture that names no tab is refused by name. The call takes the tab as an identity, as UTERM-064 M1 builds
  it, and a pane capture shows the pane as the user sees it, its selected tab included, under the tab scope. Amended
  2026-11-28; see Decision Log.

**As built:**

- A script captures through three new ScriptWire calls, `capture`, `read-capture`, and `discard-capture`, which the Janet
  module offers under those names. A capture names its target as a tab, a pane, or a full page. A tab or full-page
  capture takes a tab identity or the own-tab alias, and a pane capture takes a pane identity and no tab. A call that
  names the wrong kind of place is refused by name. The call needs pane control and the pane capture power.
- The reply is held until the PNG is ready. It is a record of the handle, the PNG's byte size, whether the image was
  clamped, and its scale. The PNG reads back in chunks of at most 48 KiB as a byte string with its offset, and an
  empty chunk ends it. A read keeps the handle. A failure of the capture itself raises the usual struct of kind and
  message. Its message begins with the reason's published name and a colon, since the wire has no reason slot.
- The host capture is one entry on the window controller. It takes the capture caller and the requester's group owner,
  so UTERM-055 M1 calls it for a driver. It runs through the service the user's capture uses, so it has the same
  pending state, cancel, and time bound. The service keys a pending capture by the pane and by who asked. A program's
  pending capture never refuses the user's, and takes no place in the clipboard's order. A second program capture of
  one pane is refused as busy. The pane shows the pending state while either asker has a capture running, and its
  cancel ends both.
- A capture reserves its result slot when it starts. Each window keeps one store of its own, and counts
  it in one app-wide budget with every other store, including the browser panes' stores that UTERM-019 built. So a
  grant's per-run byte cap holds across a capture and a browser PDF and across windows, a tab's handle cap holds across
  the stores that hold its results, and the per-result cap is each store's own. A refused result frees its slot, and so do a failure, a cancel, a
  time-out, a revoked grant, a closed pane, and a change of the pane's control. The grant's end and a pane's close
  also free results already finished and never read. The authority and the held power are checked again as the image
  lands, and a refusal there frees the slot.
- A refusal decided before anything is drawn goes in the reply alone, and the pane never shows a pending state for it.
  The service now marks the pane pending only when the capture is still running after the applet was asked. Each
  reason knows whether it is a refusal. A capture that ran and failed tells the user once for each pane and grant,
  naming the pane and the program, and the grant's end spends that allowance again. The notice goes out under the
  program's own status source, the one its own posts use, so it is labeled with the program and counts against that
  source's budget. It was first posted as the host, whose lines are never budgeted. A user's cancel raises no notice.
- A tab capture of a tab outside the program's scope is refused with `outside-tab-scope`, and so is a pane capture whose
  tab bar shows one. The host resolves a tab for a capture without the scope filter that find and the commands apply, so
  the applet answers by name instead of the place answering as not found. A tab the program may not capture still shows
  in the pane's listing, as it did. The browser adopted `TabScoping` with the scope its owner filter always had, and the
  scope is asked again when the page lands. The questions applet's scope for a program is empty.
- A capture never shows a file the caller may not read. The image viewer, the text viewer, the data viewer, and the map
  viewer ask the same predicate the viewers' replies ask, through the read access the capture caller now carries. The
  image viewer also asks it of the image's real path. A caller with no access object reads nothing. The refusal is a
  fourteenth published reason, `outside-read-scope`, pinned in the reason-names test. The map viewer refuses a capture,
  tab or pane, before it draws anything, for a caller that may not read its file. The user chose this on 2026-11-29,
  since the map's region is fitted to the file's pins after a load and so shows the file's extent. A map with no file,
  or one the caller may read, captures whole, with the program's own pins.
- Pane capture is at edition 1 and left the kinds that grant nothing, so a program that holds it can capture and an
  approval made at edition 0 asks again. Its review text and display text name an image of what a pane or tab it
  controls shows, the output of earlier commands in the tab it runs in, and files only where it may read them. They say
  nothing of PDF output or find in page. The script lint counts a capture as pane control and as a use of the declared
  capture power. The Janet module's documentation and `docs/scripting.md` describe the calls.
- The bug on the image viewer's read scope is fixed by this milestone's read-scope rule.
- The UI classes the change reaches are `TerminalUITests`, `BrowserUITests`, and `DataViewerUITests`, which run the
  user's screenshot commands through the service whose pending state now follows both askers. One UI test, added on
  2026-12-06, drives a program's capture:
  `ScriptRunUITests/testAScriptCapturesItsTerminalInAMinimizedWindowAndAViewerIsRefused`.
  It reads the size of the image it gets. It does not look at the pending state or the cancel of a program's capture,
  so those were not seen on screen, and no screenshot of one was taken. Whether a real terminal tab, a real web page,
  and a real map in the app give the images
  these tests prove with fixtures is left to the user.

### M6: Amend UTERM-019

**Status:** DONE

Lands before UTERM-019 M1 ships, and does not wait for M1 to M5 here.

- UTERM-019's text names one pane capture power for every applet, and browser capture no longer appears as its own kind
- `:browser/snapshot` is gone from UTERM-019's capability set, and its snapshot checks point at this proposal's host
  capture
- UTERM-019's rule that next-events is the only command that waits names the capture's held reply as a second one
- If UTERM-019 M1 shipped first, browser capture is widened to every applet by moving the kind's edition, and an
  approval made at the earlier edition covers nothing of it
- The amendment says that UTERM-019's PDF, find, and cookie results keep their own browser read-result, and that exec
  drivers' browser snapshot moves to UTERM-055
- If UTERM-019 M4 shipped `:browser/snapshot` first, the removal follows UTERM-019's rule that a dropped feature leaves
  the capability set

**As built:**

- UTERM-019 now names one pane capture power for every applet, and its text has no browser capture kind. Its
  "Permissions", "Widened browser read and browser navigation", "Commands that wait", "Capability names and the
  unavailable error", "Permission descriptor format", "Who builds the permission descriptor rules", "Large results",
  and "Full-page snapshot" were rewritten in place. So were two risks, M1, M3, M4, and the UTERM-004 Impacts line. It
  gained a UTERM-054 Impacts line.
- The two decisions marked `**Decided by:** user, 2026-11-27` changed only their capture parts, because the user kept
  this amendment on 2026-11-22.
- UTERM-019 M1 and M4 have not shipped, so the two conditional checks about either shipping first did not apply.
  Nothing was widened by an edition.
- The held reply is worded as a host ScriptWire call, not an applet `mayWait` command.
- UTERM-019 M4's snapshot, full-page, and clamp checks moved to M2 here, which gained two checks for them.
- The power's descriptor name is `pane-capture`, added by UTERM-019 M1 unless M5 here adds it first. Neither proposal
  named it before.
- The divergences are in UTERM-019's Decision Log entry of 2026-11-28.

## Decision Log

- 2026-11-22: Drafted from the "Screenshot of a pane or tab" idea. The user chose copy and save as separate commands, a
  viewport capture plus a full-page variant for the browser, and capture by scripts and controllers for every applet.
- 2026-11-22: (addition) The user added program capture for every applet to the scope.
- 2026-11-22: (addition) The user chose Save Screenshot As… beside Copy. The idea named only taking a screenshot, so
  file writing, the save panel, and the default name and folder come with it.
- 2026-11-22: Revised after the draft's design critique. "Scripts and controllers capture too" said the PNG bytes read
  back "under UTERM-019's read-result shape". That shape is scoped to browser tabs, so the command, handle, and event
  stream became the open question "Where a program's capture command lives". The grant now names a bound under ADR-14
  P15. "Version skew" was added. The save route was corrected: it said Save writes through `AtomicFile` as the map
  viewer does, but the map viewer uses its own temp-and-swap write. The thread rule was corrected: it said WebKit's
  completion handlers run off the main thread, but WebKit and view rendering run on it. A time bound and cancel were
  added to pending captures. The open questions gained options for an upstreamed terminal patch, tab commands that
  follow the tab bar, a capture of the selected tab, owner-level tab scope, and an amendment to UTERM-019 before its M4
  ships. "Or a setting" was dropped from output scale. Risks were added for UTERM-019's unbuilt parts, ADR-15's status,
  and stale frames.
- 2026-11-22: Revised after the re-check. "Version skew" said a new driver on an old app gets an unknown-command error.
  That holds only on the existing `command` or `paneCommand` frame, since an unknown frame type ends the driver, so the
  bullet now says so. It gained the policy file direction. The host-level capture candidate now names its event
  carrier, and a pending-reply candidate was added. The browser capture amendment's gate moved from UTERM-019 M4 to M1,
  which creates the kind.
- 2026-11-22: Revised after the third critique pass. "Scripts and controllers capture too" said "the command replies at
  once with a handle, and a completion event names the handle". That reply shape was this draft's own mechanism, not
  the user's choice. It contradicted the pending-reply candidate, so the shape moved to "Where a program's capture
  command lives". "Version skew" now names the `refused` answer an older app gives for an applet that takes no
  commands. These fixes were not re-checked, since the proposal loop allows three passes.
- 2026-11-22: Review start: 5 milestones, 8 settled decisions, 9 risks, no `**Live after:**` lines or row gates, at
  commit "Leave UTERM-054's program reply shape open and name the old-app refusal". No out-of-scope statements. The user
  asked for an autonomous review of all 10 open questions.
- 2026-11-22: (autonomous) The terminal captures through a local libghostty patch that updates cells under the state
  mutex, draws under the draw mutex, and completes through a render-thread callback. Offering it upstream waits on the
  user. Converged in 1 pass.
- 2026-11-22: (autonomous) One pane capture power covers every applet. UTERM-019 is amended before its M1 ships, with a
  version 2 widening of browser capture as the fallback if M1 ships first. Converged in 1 pass.
- 2026-11-22: (autonomous) A program may capture only what its tab scope covers: the tabs it opened plus its source
  tab, checked against every tab the image shows. Converged in 1 pass.
- 2026-11-22: (autonomous) Capture is a host-level operation. Scripts reach it through new ScriptWire calls with a held
  reply. Program copy takes a capture handle through an image clipboard write. Exec drivers wait for UTERM-028's offer.
  Converged in 1 pass.
- 2026-11-22: (autonomous) Amended "Capture never blocks the main thread": a program's pending capture never refuses
  the user's capture, under ADR-14 P15. It said only that a second capture of the same pane is refused. Amended
  "Scripts and controllers capture too" to the held-reply shape. It said the shape was a handle with a completion
  event or a pending reply. Amended "Version skew": exec capture is offered through UTERM-028. It said capture rides
  the `command` or `paneCommand` frame.
- 2026-11-22: (autonomous) Every capable applet offers Copy Screenshot, Save Screenshot As…, Copy Pane Screenshot, and
  Save Pane Screenshot As…, with fixed titles. The browser adds the full-page pair. Converged in 1 pass.
- 2026-11-22: (autonomous) An applet captures only the target states its milestone proved, and refuses the rest with an
  append-only reason. Converged in 1 pass.
- 2026-11-22: (autonomous) A program saves a capture by reading its bytes and writing them itself. No program save panel
  is added. Converged in 1 pass.
- 2026-11-22: (autonomous) The map viewer checks view capture first and falls back to `MKMapSnapshotter`, with pins
  from the live marker views. Converged in 1 pass.
- 2026-11-22: (autonomous) Screenshots use the window's backing scale with recorded density, a safe title plus
  timestamp name, and the system screenshot folder with a Desktop fallback. Converged in 1 pass.
- 2026-11-22: (autonomous) The screenshot commands get no default key. Converged in 1 pass.
- 2026-11-22: (autonomous) Coherence review. The terminal records each tab's owner and adopts `CallerOwning`, so a
  program's capture follows the tab scope. Amended "Which panes a program may capture": it said every applet without
  per-tab owners counts a target pane as wholly the program's. Converged in 1 pass.
- 2026-11-22: (autonomous) Exec capture is a new exec protocol version with capture, read-result, discard, and an image
  clipboard write. Amended "Version skew": it said exec capture was a frame type offered through UTERM-028, which
  offers versions, not frame types. Converged in 1 pass.
- 2026-11-22: (autonomous) A program's refusal goes in its reply only. A running program capture shows the pending
  state and cancel, and a run posts at most one failure notice per pane. Amended "Capture never blocks the main
  thread": it said a failed capture shows an alert. It now posts a non-modal status notice, so it never takes focus.
  Converged in 1 pass.
- 2026-11-22: (autonomous) Coherence review. `:browser/snapshot` leaves UTERM-019's capability set, so one viewport
  capture has one program shape. M6 owns the UTERM-019 amendment and its version 2 fallback. The terminal risk now
  names the patch instead of a spike.
- 2026-11-22: (addition) The full-page variant was the user's choice, but the idea named only a pane or tab capture.
  This entry tags it.
- 2026-11-22: Growth question: the coherence pass added terminal tab owners, an exec capture version, an image
  clipboard write, a refusal and failure split, a notice bound per run, and the UTERM-019 amendment, all serving
  program capture. The user kept the owners, the split, the bound, and the amendment as correct and justified. The user
  dropped exec capture, since no proposal plans an exec-capable applet, and program copy to the clipboard, since the
  ask was program capture. Both went to the ideas file. Removed the settled "The exec wire for capture". Amended
  "Scripts and controllers capture too", "Where a program's capture command lives", and "Version skew", which said a
  program copies a capture by handle and exec drivers capture through a new protocol version.
- 2026-11-22: Re-check of the coherence fixes. Amended "Version skew" and "Where a program's capture command lives":
  they said ScriptWire ships in the bundle, so the capture calls carry no skew. Native controller entries speak
  ScriptWire from outside the bundle and are refused at hello by any ScriptWire change. The proposal now states this
  and accepts it, and the conflict with ADR-13 is filed as a bug. (autonomous)
- 2026-11-22: Review gate: the user kept the system screenshot folder. On exec drivers' browser snapshot, which the
  UTERM-019 amendment would have dropped, the user chose to bring exec capture back as its own proposal, UTERM-055.
  M6 now moves the exec snapshot to UTERM-055 instead of dropping it.
- 2026-11-22: The user accepted the proposal. No decision earns an ADR: program reach and authority are ADR-14's and
  ADR-15's, and the rest is scoped to this feature.
- 2026-11-22: Correction of fact for the growth question entry. It gave "since no proposal plans an exec-capable
  applet" as the reason for dropping exec capture. The map viewer and image viewer accept exec drivers today. The
  outcome stands, since exec capture returned as UTERM-055.
- 2026-11-22: Scheduled as UTERM-054 M6, UTERM-054 M1-M4, and UTERM-054 M5 in queue.md.
- 2026-11-23: Reopened design for one question, "What a program's capture shows of a file the program may not read",
  from bug triage of `20261122-capture-bypasses-image-viewer-read-scope`. The tab-scope rule checks no file read scope,
  so a program's capture of its source pane can show a user-opened file that the image viewer's and the map viewer's
  contracts withhold. The status stays `accepted`. M5 waits for the answer. M1 through M4 are user capture only and do
  not.
- 2026-11-23: From UTERM-056's acceptance. "Version skew" and the native-controller risk accepted the refusal for this
  proposal, with "the fix is a ScriptWire design call filed as a bug". They now accept it until UTERM-056 lands.
- 2026-11-26: From UTERM-062, which gives the viewers tabs and per-tab owners. The tab scope rule counted a pane of an
  applet with one tab as wholly the program's. Now a driver's own pane counts as wholly its own, and a viewer group
  pane's tab scope is the tabs the program owns. The open question on a file the program may not read gained the
  sub-question of tab titles in a pane capture.
- 2026-11-26: Settled "What a program's capture shows of a file the program may not read": a capture never shows a file
  the caller may not read. Part of an image from such a file is left out, as the map's file layer is, and a capture
  whose content is such a file is refused with a named reason. Unreadable tab titles show blank once UTERM-062 lands.
  The user chose this. M5 no longer waits on the question, and gained checks for it.
- 2026-11-27: From UTERM-063. ScriptWire and the exec wire are at 0 and do not bump, and a permission kind carries an
  internal edition in place of a version. The capture calls land in place after UTERM-063 M2.
  - Amended "Version skew". It said "The capture calls change ScriptWire, so a native controller built against the
    earlier version is refused at hello", accepted "until UTERM-056 lands", and that UTERM-055 adds exec capture "in its
    own version". A native controller built earlier is refused by name and rebuilt.
  - Amended the decision "How a program's capture power relates to browser capture" and M6. They said browser capture
    is widened "under a version 2 of the same kind", and that "an approval under version 1 then covers only the
    browser". The kind's edition moves instead, and the user is asked again.
  - Amended the Impacts line for UTERM-055, the exec-capture bullet in "Where a program's capture command lives", the
    native-controller risk, and the risk on the power becoming a published name. That risk said "the power is versioned
    in the descriptor format".
- 2026-11-27: Brought in line with UTERM-063 at the user's direction. Three leftovers in the options and "Version skew"
  said: "a descriptor that names the capture power is refused at load, as UTERM-004 format 2 refuses every unknown
  kind", per-applet capture commands are "added to that applet's command schema with a schema minor bump", and every
  candidate "waits for UTERM-028's version negotiation". There is no format 2, no schema bump, and no negotiation at 0.
  The text now says the descriptor reader refuses an unknown kind, a schema change lands in place at 0.0, and a new
  frame or call lands in place at version 0. "Version skew" said an older uniterm "loads no policies, marks the file
  read-only, and remembers no trust until the user upgrades". It now says the older app grants nothing from the entry
  it cannot read, keeps it byte for byte, and counts it, and every other approval keeps working, per UTERM-067. The
  risk on remembered trust said the same and is reworded, with its impact lowered from medium to low.
- 2026-11-28: M6 amended UTERM-019 in place, as the user kept on 2026-11-22. See UTERM-019's Decision Log entry of the
  same date for each passage's prior wording. Amended M2: UTERM-019 M4's checks that a full-page snapshot renders
  fixed, transformed, and canvas layers, and that a huge page cannot force a bitmap past the clamp, moved here. M2
  built the route and clamp, and had neither check. (autonomous)
- 2026-11-28: Amended for UTERM-019's M6 amendment, which moved the full-page route's ownership here. (autonomous)
  - Dependencies said UTERM-019 supplies "the browser's full-page snapshot". It now lists the handles and byte cap only.
  - The Impacts line on "Full-page snapshot" said "The user's full-page capture uses the same route and the same clamp
    on pixel area. Whichever proposal builds it first owns the code, and the other reuses it." M2 builds both.
  - The Impacts line on the browser capture permission gained that whichever proposal ships first adds the power's name.
  - "The browser captures the viewport, and offers a full page" said the route was UTERM-019's "Full-page snapshot"
    route and the clamp was "as UTERM-019 settles". The user's choice of the full-page command is unchanged. Only the
    owner of the route changed.
  - "What an unselected tab or a hidden pane captures" said "UTERM-019 M4 requires a snapshot of an unselected tab to
    work or return a structured error". It requires that of PDF output.
  - The huge-page risk said the clamp was "as UTERM-019 settles". The UTERM-019 dependency risk said M2 builds the route
    "if UTERM-019 M4 has not, and UTERM-019 reuses them". It is now unconditional. M2's check said "through UTERM-019's
    route".
  - "How a program's capture power relates to browser capture" said "If UTERM-019 M1 ships first, browser capture is
    widened to every applet by moving the kind's edition. An approval made at the earlier edition then covers nothing
    of it". UTERM-019 no longer creates a browser capture kind, so this is moot. The decision text says instead that the
    power's review text names PDF output and find in page from its first edition. M5's descriptor check says the same.
    This answers ADR-14 P10 for a power that ships before UTERM-019 M4.
  - The Context said "UTERM-019 M4 plans a browser snapshot for controller scripts, with a handle, chunked reads, and a
    full-page route." It now says UTERM-019 planned one, and the snapshot lives in this proposal's host capture.
- 2026-11-28: M1 built (autonomous, work-queue best guesses).
  - Amended M1's first check. It said an applet without the capability "offers no screenshot command in the menu or the
    palette". It now says the four commands are disabled in both. The decision says "disabled or absent". Disabled keeps
    the fixed titles in the palette and the menu, as every uniterm-owned command that does not apply does.
  - Amended M1's large-PNG check. It said the write "stays within ADR-08's main-thread budget". ADR-08 sets no number.
    The check now names 100 ms, which is about seventy times a measured 1.4 ms write of a 14 MB PNG.
  - Amended "Copy and save are separate commands". It said the save goes "through the map viewer's Save As route". The
    route moved into the shared `FileReplacement`, which both now call, so the two cannot drift. A new file whose
    creation raced another save falls back to a replace, so two saves to one new path both report a write.
  - The time bound is 10 seconds, internal, with no setting. It covers the capture and the encode, and never the save
    panel. A completion after the bound or a cancel finds its sequence number retired.
  - The Copy the user ran last owns the clipboard. A Copy that finishes while a later Copy is still running is held.
    If the later Copy writes, the held one is dropped with no notice. If the later Copy ends without writing, because
    it was cancelled, timed out, or failed, the held one writes. A later failed Copy never erases an earlier success.
    The text said only that the last Copy owns the clipboard, so this fills a gap and changes no wording.
  - A successful Copy or Save posts an info message to the status bar, such as "Copied a screenshot of …" or "Saved a
    screenshot as …". A Copy has no other visible effect. A Save's panel shows the user's own choice, and the message
    confirms where it went.
  - The save's temporary file name holds no part of the target's name. The first build named it from the target's name
    plus 46 bytes, so a default name near the 255-byte limit failed with ENAMETOOLONG on a name the app suggested. The
    map viewer's earlier Save As write had the same flaw.
  - View rendering is capped at 50 million pixels, which is 200 MB of bitmap and covers an 8K display. A bigger capture
    returns `too-large`.
  - The commands sit in File, section 1. The palette shows a pane's missing commands disabled.
  - Two checks stay with the user: a screenshot of each applet in the real app, and a minimized window, which no test
    can make.

- 2026-11-28: M2 built (autonomous, work-queue best guesses).
  - Amended "The browser captures the viewport, and offers a full page" and M2's checks on the route. They said the route
    is `takeSnapshot` with a rect over the content size, with rasterized `createPDF` output as the fallback "when WebKit
    leaves the off-screen part blank". A spike on macOS 26 showed `takeSnapshot` leaves it blank, so the route is the
    PDF, and the fallback clause is gone. The PDF drew fixed, transformed, and canvas layers where the page puts them.
    UTERM-019's "Full-page snapshot" and its off-screen paint risk carried the old wording, and were amended in place.
    See UTERM-019's Decision Log entry of the same date.
  - The clamp crops to the top left. The milestone left crop, scale, or refuse open. A scaled image of a long page is too
    small to read, and a refusal loses the top of the page, which is what a reader wants. A side limit of 16 384 pixels
    joins the area limit, so a very wide page cannot pass the area limit as a one pixel sliver.
  - A clamped image posts a warning, not an info message. Its text says the page was too large to capture whole.
  - Amended M2's check on the error page and a page dialog. It said both give "the image the screen shows". WebKit's
    snapshot of a page that waits on its own dialog does not finish until the dialog is answered, so the capture returns
    the new reason `page-blocked` at once. The reason is the tenth published name. The error page is native and captures
    as the screen shows it. (autonomous, addition)
  - Added a check: a tab that has loaded nothing returns `no-content` for every target, since WebKit fails a snapshot of
    one. A tab whose first load failed shows the error page and is not refused, which a test found and fixed.
    (autonomous, addition)
  - Amended M2's check on a user capture and a program capture at once. It would need program capture, which is M5. M2
    proves two overlapping captures through the applet, one with a fixture program caller. M5 already holds the check that
    a program's pending capture never refuses the user's.
  - Amended M2's check on the oldest supported macOS. uniterm supports macOS 26 only, so the check names macOS 26.
  - Full page while the error page shows returns the tab capture. A full-page image with an overlay pinned to its top
    would match neither the document nor the screen.
  - The Markdown viewer takes the viewport, never the full page. The decision says the full page exists only for the
    browser. A Markdown pane that has not rendered returns `no-content`.
  - Amended M1's As built: Markdown no longer returns `unsupported-content`, and the published reasons number ten.
- 2026-11-28: M3 built (autonomous, work-queue best guesses).
  - Amended "How the map viewer captures" and M3's second check. They said "a snapshot that cannot get its tiles, such as
    offline with none cached, returns a structured error". The check showed `cacheDisplay` renders the map, so no
    snapshot is taken and nothing fetches tiles. The error now applies to a map whose tiles failed to load, which the
    applet already tracks for its status bar warning. A map that is only loading captures what the screen shows.
  - A new reason, `tiles-unavailable`, is the eleventh published name. `no-content` would have told the user "the pane has
    nothing to show yet" about a map with pins, and `render-failed` names a bitmap fault. (autonomous)
  - The decision said the pins are drawn "from the live marker views" over the image. The check showed they must be,
    since the map's drawing leaves its annotation views out, shown or not. They are drawn through the view capture
    helper, and a marker that fails to draw fails the capture.
  - The tab is the map alone, with the place search and the failed-file box left out. The pane holds both.
  - Amended M1's As built: the published reasons number eleven.
- 2026-11-28: M4 built (autonomous, work-queue best guesses).
  - Amended "How the terminal captures". It said the call "draws the surface's current frame into a caller's buffer". The
    patch draws into the renderer's own swap-chain target, and lends the pixels to the callback while it holds the draw
    mutex, so no second buffer or copy happens under the renderer's control, and the caller copies. The draw mutex now
    covers the callback too, which is what keeps a later frame from reusing the target while it is read. A caller that
    copies slowly would hold the renderer, so the session copies and returns.
  - M4's check on the patch passed on the pinned build, so the route stays. The patch also fixes the pinned
    `IOSurface` wrapper, whose `lock` and `unlock` ignored a result and did not compile once something called them.
  - The terminal proves an unselected tab, a pane in a background window, and a minimized window, since its draw does not
    depend on the view being on screen. This agrees with "What an unselected tab or a hidden pane captures", which lets an
    applet capture a state its milestone proved. A source tab therefore captures after the user switches tabs.
  - A pane capture of an unselected tab is refused as `unselected-tab`, since the pane's chrome belongs to the selected
    tab.
  - A new reason, `outside-tab-scope`, is the twelfth published name. No existing name says that the image would show a tab
    the caller does not own. `unsupported-content` would blame the pane, and a refusal that names the scope lets a program
    switch on it. M5's scope check uses it. (autonomous)
  - Amended M4's checks on a script's capture of a sibling tab, its source tab, a layout's first tab, and a program and a
    user capture at once. Each needed program capture through ScriptWire, which is M5. M4 proves each through the applet's
    capture with a fixture program caller, as M2 did, and through the host where the host owns the piece. M5's scope check
    names the reason and the first-tab case, so the ScriptWire half is held there.
  - The generic tab open takes the caller, so the terminal records a program's tab. The requirement is
    `openTab(startingIn:for:)`, and the old one-argument call stays as an extension for the user's own open. The browser
    ignores the caller, since a program opens its tabs through the browser's own command.
  - The tab-scope rule lives in a small protocol the applet adopts, so M5 and the exec drivers ask the applet and never
    switch on a type. The caller's source tab is optional. An external program has none, and its scope is the tabs it
    opened. A REPL counts as one tab for every caller.
  - The unselected-tab frame, the hidden frame, and the scope check hold for the terminal and the REPL. The map, image,
    text, data, and questions applets keep refusing every state their own milestones did not prove.
  - The tearing check could not fail on the draw lock, since the render thread runs the capture message and the draw one
    after the other. The test was renamed to what it proves, that a frame is one whole redraw. The lock is structural and
    untested, and M4's check says so.
  - M5's scope check needs the browser to adopt `TabScoping`, which it does not yet. Without it the browser's tabs would have
    no applet-owned scope for M5 to ask. M5's text says so. (autonomous)
  - The surface's color space is read from the surface and passed to the callback, instead of assumed to be Display P3. The
    pinned build tags it Display P3 today, and a later change would then carry through. The frame cap fell from 100 to 50
    million pixels, the view capture's cap.
  - The terminal's capture tests now set the process environment the integration tests set, before they start their engine.
    libghostty keeps the environment it saw at its first engine, so a test class that ran first, without the integration
    tests' `ZDOTDIR` and `SHELL`, made a later shell read the developer's dotfiles, whose host name differed in case. That
    failed `testAnOSC7ForAnotherHostReportsItsHostAndKeepsTheDirectory` in the full suite. The patch was not the cause.

- 2026-11-28: Amended after the row's review of M1-M4. (autonomous)
  - A named tab that the applet does not have got `unselected-tab` from the shared refusal and `no-content` from the
    terminal and the REPL. The reasons now mean one thing each. `unselected-tab` is a tab the applet has that is not
    showing. A tab it does not have is `unknown-tab`, in every applet. `no-content` stays for a pane with nothing to
    draw. No existing name fit an absent tab, so `unknown-tab` is the thirteenth published name, appended and pinned in the
    reason-names test. The shared refusal now takes the applet's tab list instead of its selected tab alone.
  - Amended M1's As built reason count and its note on unselected tabs. They said twelve names and that a tab that is not
    selected returns a reason. Amended M3's check on the shared refusal and M4's check on the terminal's refusals, which
    named only the unselected tab.
  - The `unsupported-content` message said "the pane's content cannot be captured yet." A full page request to an applet
    with no page never becomes supported, so "yet" misled. The message now reads "the pane's content cannot be captured
    that way." The name is unchanged.
  - The session-frame failure mapping was written twice, in the terminal and the REPL, with the same draw and drop flow.
    Both now call one function in a new `TerminalCapture` target, which sees AppletKit and TerminalSurface and names no
    GhosttyKit type, so ADR-01 holds. AppletKit and TerminalSurface still know nothing of each other.
  - The bitmap context and its pixel guard were repeated in the view capture's three routes, the text viewer's PDF
    overlay, and the browser's PDF rasterizer. They share `BitmapContext` in AppletKit, which refuses a bitmap with no
    pixels as `no-content` and one past the caller's cap as `too-large`. Each caller keeps its cap, which is the view
    capture's 50 million pixels. The terminal frame copy in TerminalSurface keeps its own mirrored guard, since
    TerminalSurface cannot import AppletKit.

- 2026-11-28: Moved the ScriptWire half of UTERM-069 M1's check that pane, tab, and capture calls are each tested for
  every source kind into M5's checks. No ScriptWire capture call exists until M5, so M1 of UTERM-069 tests capture scope
  at the applet, with `CaptureCaller` and `TabScoping` for a tab source, an external program, and the REPL's one tab, and
  built the host's `captureCaller` that M5's call takes. (autonomous, work-queue best guess)
- 2026-11-28: Amended "A program's tab scope in a terminal pane" for UTERM-069 M2, which removed Grant Access. The
  decision said the source tab comes from the tab whose session the binding's root belongs to, as if a grant could
  also bind a root. The only binding left is the one ancestry finds, and a program that runs in no tab is external
  and has none. The tab-scope rule and the checks are unchanged. (autonomous, work-queue best guess)
- 2026-11-28: Amended M5. UTERM-064 M1 found no capture call in the code, so its check that a pane capture names a
  pane and no tab, and that a content or full-page capture names a tab, moved here as a new check. M1 built what it
  rests on: identities for panes and tabs, a command to an applet with tabs naming a tab, and a command that acts on the
  pane naming the pane. (autonomous)
- 2026-11-29: Amended for UTERM-019 M1, which added the `pane-capture` name. (autonomous)
  - Amended "How a program's capture power relates to browser capture". It said "The power's review text names PDF
    output and find in page from its first edition, even when it ships before UTERM-019 M4 adds them, so an approval
    never gains a meaning it did not consent to, under ADR-14 P10." UTERM-019's "Widened browser read and browser
    navigation", which the user decided, says each build's review text describes only what that build grants. The
    decision text now gives the power edition 0 with a sheet that says no command grants it, edition 1 at M5 with the
    capture text, and edition 2 at UTERM-019 M4 with PDF output and find in page. A later bullet below quotes the text
    that this replaced.
  - Amended M5's check "Its review text names what a capture of the source pane reveals, and the browser's PDF output
    and find in page". It now says the kind joins at edition 0 with text that says no command grants it, M5 moves it to
    edition 1 with the capture text, and UTERM-019 M4 moves it to edition 2 with PDF output and find in page. The
    decision text changed the same way. It had said the text "names only what a capture grants in the build", which is
    nothing until M5 builds the call.
  - The name was added by UTERM-019 M1, so M5 here reuses it, as its check says.

- 2026-11-29: Amended for UTERM-019 M2, which made a kind whose sheet grants nothing hold no power. (autonomous)
  - Amended M5's check on the descriptor kind, from UTERM-019 M2. It said "This milestone moves it to edition 1, and
    its review text names what a capture of the source pane reveals and nothing about PDF output or find in page. An
    approval made at edition 0 asks again." UTERM-019 M2 made a kind whose sheet says this build grants nothing hold no
    command power. Pane capture is one of those kinds at edition 0, so M5 takes it out of that set when it moves the
    kind, or a program holding it would still be refused.

- 2026-11-29: M5 built (autonomous, work-queue best guesses).
  - Amended "Where a program's capture command lives". It said the calls are "capture, read-result, and discard". The
    calls are `capture`, `read-capture`, and `discard-capture`, so the Janet module has no second function named
    read-result beside the browser's command of that name. UTERM-055's exec frames keep their own names. (autonomous)
  - Amended M5's check "The ScriptWire capture call is tested for each source kind". It said "A pane source's capture
    follows the exec driver's own checks." ScriptWire has no pane source, since an exec driver does not speak it, so the
    clause is tested with UTERM-055 M1's exec frames. A tab source and an external program are tested here. (autonomous)
  - Amended M5's check "A script's capture of its own questions tab works or returns a named refusal". A questions
    pane holds other requesters' tabs and their typed answers, and no program owns a tab in it. The check now says a
    program never captures one. The pane is unreachable to a program, which answers as a place it may not reach, and the
    applet's scope for a program is empty. (autonomous)
  - The ScriptWire failure has no slot for a reason, as UTERM-055 says. A capture's failure carries the reason's name as
    the start of its message, such as "outside-tab-scope: ...". The message's first word up to the colon is the name a
    program switches on. A new failure kind or reply form was not added. (autonomous, addition)
  - A tab or full-page capture that names a tab outside the program's scope is refused with `outside-tab-scope`, which
    the check names. Find and the commands answer such a tab as not found. The host resolves a capture's tab without the
    scope filter so the check holds. The tab's identity is already in the pane's listing. (autonomous)
  - A new reason, `outside-read-scope`, is the fourteenth published name. It is the named reason the read-scope
    decision asks for. (autonomous)
  - A capture reserves its result slot when it starts, so a full tab refuses it before any image is drawn. The handle
    is known to the program only once the reply comes, so no discard can name a pending capture. A time-out, a cancel,
    and a revocation free the slot themselves. (autonomous)
  - A refusal decided before anything is drawn shows nothing, and a failure that ran posts one notice for each pane and
    grant. The reasons that count as refusals are the ones decided from the request and the pane's state: an
    unselected tab, a hidden pane, a minimized window, content that cannot be captured that way, a tab outside the
    scope, an unknown tab, and a file outside the read scope. (autonomous)
  - Settled by the user on 2026-11-29: a caller that may not read the map's file is refused, since the map's region is
    fitted to the file's pins and shows the file's extent. See the Decision Log of that date.
  - A handle reserved for one kind of caller is refused to the other for a read and for a discard. The shared result
    store refused only the read, so the capture's own store of handles refuses the discard too. Closing the window
    closes each pane, which already ends a program's pending capture and frees its results, so the separate cleanup in
    the window's close was redundant and was removed. (autonomous)
  - The capture's review text says an image of the tab the program runs in shows everything visible there, and that
    any other tab must be one it opened. The first wording said it never shows a tab it did not open, which
    contradicted the source tab. (autonomous)

- 2026-11-29: From the final review of the run. (autonomous)
  - Amended "What a program's capture shows the user" and M5's As built. The notice posted as the host, whose lines the
    status queue never budgets, so a controller failing captures in many panes raised one for each. UTERM-047 keys a
    program's lines by its source and budgets each source. The notice is now posted under the program's own source,
    taken from the transport as its other posts are. The one-notice-per-pane-per-grant rule is unchanged. This revises
    M5's own earlier choice. (autonomous)
  - Amended M5's As built on the result store. It said the store is the one UTERM-019 built. The window's store counted
    its bytes and handles alone, so one grant could keep a run's cap in each browser pane and again in captures. The
    window set now owns one app-wide budget that counts every window's capture store and every browser pane's store
    together. See the UTERM-019 Decision Log of 2026-11-29 from the final review. (autonomous)

- 2026-11-29: The user decided the map's part of "What a program's capture shows of a file the program may not read".
  - Amended that decision's map bullet, M5's check on the map, and M5's As built. The decision said "The map viewer
    captures without the file layer and without its rows in the pin list when the caller may not read the map's file. A
    program's own pins still show." The M5 build left the region open, since it is fitted to the file's pins after a
    load and shows the file's extent. The user decided that a capture of a map that shows a file the caller may not
    read is refused with `outside-read-scope`, tab and pane alike. A map with no file, or one the caller may read,
    captures as before. The code that drew the map without the file layer is removed. The decision is the user's, so
    its `**Decided by:**` line names the user and 2026-11-29.
- 2026-12-10: Correction of fact in four As built lines. A UI test added on 2026-12-06 minimizes a window and drives a
  program's capture, and uniterm has no setting for the user's colors or fonts. The entry of 2026-11-28 that says "a
  minimized window, which no test can make" stays as written. The removed text, word for word:
  - M1 As built: "A test cannot minimize a window. The host maps a minimized window and a hidden view to the two
    states and the applets refuse both, so the unit tests cover the refusal and the UI tests cover nothing of it."
  - M4 As built: "A test cannot minimize a window, so the applet tests prove only that the states are not refused."
  - M4 As built: "A screenshot of a terminal in the real app, with the user's own colors and fonts, is left to the
    user. So is a minimized window, which no test can make."
  - M5 As built: "No UI test drives a program's capture, so the pending state and the cancel of a program's capture
    were not seen on screen, and no screenshot of one was taken."

  The test is `ScriptRunUITests/testAScriptCapturesItsTerminalInAMinimizedWindowAndAViewerIsRefused`. Its limits are
  in the M1 As built line.
  `TerminalConfig.make(palette:)` builds the terminal's config from the Light or Dark palette alone, and ADR-04 says
  uniterm does not load the user's Ghostty config. See
  `spec/bugs/20261210-proposal-text-stale-after-later-changes.md`.

## References

- ADR-01: libghostty stays behind the terminal surface protocol
- ADR-04: uniterm owns key bindings
- ADR-05: each applet decides how it responds
- ADR-07: failure isolation
- ADR-08: UI responsiveness
- ADR-11: deferred applet replies never hide effects
- ADR-13: external wires stay compatible across versions
- ADR-14: a controller controls what it opened
- ADR-15: a program's operation is the user's
- `spec/ideas.md`, "Screenshot of a pane or tab"
- [UTERM-081](UTERM-081-a-controller-can-command-the-tabs-of-a-restored-pane-it-adopts.md), which hands the terminal and browser tabs a group's controller opened back to the group's
  owner after each change of control
