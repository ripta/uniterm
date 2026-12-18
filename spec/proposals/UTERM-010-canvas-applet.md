# UTERM-010: Canvas Applet

**Status:** implemented
**Created:** 2026-10-31
**Updated:** 2026-12-13

## Dependencies

- UTERM-001
- UTERM-004
- UTERM-054, for the pane screenshot M1 checks the canvas adopts
- UTERM-051, for the off-main restore step that M5's sidecar read uses

## ADR Deviations

- ADR-05 P1 and P2, no carve-out: M5 adds an app-wide maintenance hook beside the lifecycle events P1 lists. The host
  calls it when it takes the layout lock, once the launch has settled, and at quit, and P2 says the host does nothing
  else on an applet's behalf. The hook is not a per-pane lifecycle event. It is registered once for each applet type,
  for the whole app, and no pane's applet hears it. It finishes the type's own writes and removes the files no layout
  names, which no pane can know. The user chose a host hook at launch and at quit for the sweep, in the 2026-11-27
  (addition) entry, since applets have only a per-pane `willQuit`. Whether to amend ADR-05 for it is the user's call.

## Summary

A canvas applet that programs draw on. A program sends drawing commands, and the canvas renders diagrams, shapes, and
text.

## Motivation

Programs sometimes want to show a diagram, not text. A canvas pane gives them a place to draw, like an HTML canvas.

Today an outside program can write an SVG file and a Markdown file that embeds it, then open the Markdown in the text
viewer, which reloads when the file changes. A Janet script has no such path. It has no rasterizer, sent Markdown shows
no images, and the image viewer does not decode SVG. No applet takes drawing commands, updates a drawing in place, or
reports clicks back to a program.

## Design Decisions (Settled)

### Programs draw, users view

The canvas is driven by a program. It is not a drawing tool for the user.

### How the canvas differs from the image and data viewers

Original question: the write-up has not yet worked out where canvas ends and the image and data viewers begin. Settle
this before the design.

Decision: the boundary is document versus scene. A viewer shows a document: a whole payload in a file format, such as
PNG, SVG, CSV, or JSON, decoded by a format decoder. That holds whether the user opened it or a program sent it. The
canvas shows a scene. A program builds the scene from drawing commands over the existing applet-command channel, which
Janet scripts and exec drivers both use. Only exec drivers receive applet events. A Janet script hears back through
canvas commands that wait, as in "Interaction". A document never goes to the canvas, and drawing commands never go to
a viewer, so every payload has one home.

Charts stay out of scope, as UTERM-009 recorded. A program that wants a chart draws it from primitives.

The drawing model that follows is a kept scene. See "Drawing model".

Rationale: every viewer already takes program-sent documents through `uniterm/send`, so a boundary drawn by where
content came from would give a sent PNG two homes. A canvas that also took chart specs would add a second contract with
no current caller. Retracting the canvas, or moving SVG into the image viewer instead, would leave Janet scripts with no
live diagram, no in-place updates, and no clicks.

**Decided by:** user, 2026-11-27

### Interaction

Original question: whether user clicks on the canvas go back to the program.

Decision: clicks go back to the program that controls the pane, for both kinds of program. A click carries its position
in the scene's own coordinates and the scene revision it hit. When the drawing model keeps shapes, it also carries the
id of the topmost shape the program marked clickable. Exec drivers receive clicks as events over the exec wire. Janet
scripts receive them through a canvas command that waits for the next clicks. ADR-11 lets that command hold its reply,
since it has no effect. Only a program that holds a grant over the pane gets clicks, per ADR-14. Clicks wait in a
bounded queue, and the program learns how many were dropped. Hover, drag, scroll, and keys are not delivered to the
program. Drag and scroll wheel stay with the user, who pans and zooms the view with them.

Rationale: forms and palette commands cannot point at a place in a diagram, so clicks are the only way a program learns
which part the user meant. Janet scripts have no applet-event channel, so an events-only design would leave out the
scripts the Motivation names. Hover, drag, scroll, and keys have no caller yet. Hover would also be a high-rate stream,
and keys raise ADR-04's reserved-key concerns.

**Decided by:** user, 2026-11-27

### Drawing model

Original question: immediate mode like an HTML canvas, retained mode like SVG, or whole SVG documents rendered by
WebKit.

Decision: the canvas keeps a scene of shapes. The program names each shape with an id it chooses, and places shapes
in named layers, the way programs place map pins. It adds, updates, and removes shapes by id, and it can replace a
whole layer. Adding an id that already exists is an error, and so is updating or removing an id the scene does not
hold. uniterm redraws, scales, and hit-tests the scene itself.

A program can stage changes across several commands and commit them. The user sees a commit as one change, so a scene
larger than one command never shows half-built. Each commit bumps the scene revision that clicks carry. Staged changes
that are never committed are discarded when the run ends, the grant is revoked, or the pane closes. Two bounds apply.
One caps the scene a commit would produce, and a separate one caps the changes staged and not yet committed. Each
refusal names its bound. Layers do not nest, and shapes have no groups.

Rationale: shape ids are what let a click name a shape and let a program edit in place. Commits give every revision a
complete scene, which the bounds decision needs, since a large scene takes several commands. A display list has no
ids, so every update is a clear and a full resend. Pixels blur under zoom and cannot be hit-tested. Whole SVG
documents are documents, and the boundary sends documents to viewers. A bitmap placed as a shape is out for the same
reason.

**Decided by:** user, 2026-11-27

### Payloads over a bound are refused, never cut

Every bound on what a program sends the canvas, such as the 32 KiB cap on one command's arguments, refuses a payload
that passes it. The program gets an error that says the payload is too large and names the bound. uniterm never cuts
the payload to fit, and never drops or ignores it. The working bound may sit a few bytes under a transport cap, so that
uniterm can tell an oversized payload from one that fits exactly. A program draws a large scene in several commands.

An exec driver's canvas command has its own argument bound, an eighth of the 1 MiB frame, as clipboard writes do. A
command over it is refused as that one request, by name. A line past the frame itself still ends the driver with the
exec wire's "line longer than" error, since the reader never learns that line's request id.

Amended 2026-11-27; see Decision Log.

**Decided by:** user, 2026-11-27

### Programs pass their own data, and JSON is only the wire

A program sends canvas commands through the existing applet-command channel. A Janet script passes Janet structs and
tables to `uniterm/send-command`, and gets Janet structs back, errors included. uniterm's bridge converts them to and
from JSON, so a script never writes JSON in a string. An exec driver writes the same JSON itself, since JSON lines are
its wire.

**Decided by:** user, 2026-11-27

### Shapes are typed, with geometry that fits each type

The vocabulary is abstract shapes, not a file format such as SVG. Each shape names its type and carries the geometry
that type needs, in the scene's coordinate space. A line has two points. A rectangle has an origin and a size. A circle has a center and a radius. A path is a list of segments. Text has an anchor point, its string, and
its font. A shared style covers stroke, fill, and whether the shape is clickable. "The shape vocabulary" settles the
exact list.

uniterm's scene model is the source of truth. A command updates the model. The pane draws the model, fitted to the view
with the user's pan and zoom. Any saved form, such as an SVG or PNG file, is generated from the model. Nothing edits an
SVG.

**Decided by:** user, 2026-11-27

### Diagram help: connectors in the canvas, and a Janet module on top

The vocabulary includes a connector. It names two shape ids instead of two points, and a marker at either end, such as
an arrowhead. uniterm draws it from one shape's outline to the other's, and redraws it when the program moves either
shape. Every kind of program gets connectors, since they live in the canvas. A click on a connector carries its id.

uniterm also ships a Janet module for diagrams. It creates shapes and returns their ids, using ids it makes itself, so
the program still chooses every id. It connects shapes by id, and it wraps staging and commit so one drawing call is
one revision. Its layered layout is in "Automatic layout".

**Decided by:** user, 2026-11-27

### The shape vocabulary

Original question: the exact shape types for M1, the geometry each one takes, and the style fields. Also how a program
declares the scene's extent, so that scene coordinates, keeping proportions on resize, and pan and zoom have a fixed
meaning.

Decision: M1 has lines, rectangles, circles, ellipses, paths, text, and connectors. A path is a list of move, line,
quadratic, cubic, and close segments. A connector may carry waypoints that its line bends through. A rectangle has an origin, a size, and an optional corner radius.
Rectangles, circles, and ellipses take an optional label: its text, font, alignment, padding, and whether the shape
fits itself to it. A fitted shape sizes itself to its label. The label draws inside the shape, exports as SVG text,
and is part of the shape for clicks and connectors. Lines, open paths, and connectors take an optional label too. It
sits at a fraction along the shape's length, the midpoint by default, with an offset to one side and an optional
background behind its text. It has no fit flag. On a connector with waypoints the fraction follows the bent route, so
the label moves with the edge. Clicking any label counts as clicking its shape. The style fields
are stroke color, stroke width, dash, fill, opacity, and clickable.

The program declares the scene's extent: a width and a height, with the origin at the top left and y growing down. The
view fits the extent to the pane and keeps its aspect ratio. An extent change is a staged change and lands with its
commit.

Shared command dispatch validates each shape by its type. The command schema gains a case for a value whose fields
depend on a `type` field, so a field that does not belong to a shape's type is refused, never ignored.

Z-order is insertion order within a layer, and layers draw in an order the scene states. The topmost clickable shape a
click hits is the last one drawn.

Colors follow "Background and theme colors", so a drawing stays visible on a light or a dark pane.

The canvas command schema crosses the exec wire to drivers built separately, so it follows ADR-13 at version 0. A
build refuses a shape type or field it does not know, by name. At version 0 a change lands in place. An older driver's
message is read with its old meaning or refused by name, never reinterpreted, so an older driver may stop working after
a change.

Amended 2026-11-27; see Decision Log.

Rationale: the set covers the shapes the proposal named, plus ellipses and curved paths for bent edges. The schema
case keeps shared dispatch the single validator, which the never-ignore rule needs. Staged extent changes keep a commit
whole. A defined z-order gives "topmost" a meaning. Transforms and gradients have no caller yet.

Amended 2026-11-27; see Decision Log.

**Decided by:** user, 2026-11-27

### Text measurement

Original question: a program cannot fit a box around a label without knowing how wide the text draws, and only uniterm
knows that.

Decision: both. The canvas answers a read that measures a list of strings, each with its font and an optional wrap
width. It replies at once with each string's width, height, and baseline in scene units. Shapes can also size
themselves to their label with a padding, and uniterm computes their size. A program can read a shape's computed bounds
while the shape is still staged, so it can size and place its nodes in one commit. Measuring and drawing use the same
font fallback.

Rationale: measurement gives sizes before any shape exists, which layout needs. Self-sizing lets labels refit when they
change, with no round trip.

**Decided by:** user, 2026-11-27

### Saving the canvas

Original question: whether a canvas can be saved beyond the pane screenshot UTERM-054 gives every pane.

Decision: the user can export the whole scene as SVG from the palette and a menu. uniterm generates the file from the
scene model. Every string a program sent, such as a label, is escaped, and shape ids stay out of the file. Fonts name a
generic fallback family. Programs can export the scene as SVG too. "How a program gets its export" settles the
mechanism. An exported file cannot be reopened as a live canvas.

Rationale: the screenshot holds only the visible view, in pixels. An SVG keeps the whole scene as vectors. A Janet
script cannot write its own file under its default sandbox, which denies file writes, so programs get the export too.

Amended 2026-11-27; see Decision Log.

**Decided by:** user, 2026-11-27

### The applet contract and what the description saves

Context from UTERM-001, which shipped the applet contract. ADR-05 and ADR-06 cover its lifecycle and its description
versioning. An ADR for the rest of the contract is a candidate in UTERM-001's Decision Log. This proposal may reshape
it, so it is not written yet. Every applet implements:

- A view the pane hosts, a title, and status bar segments.
- `start`, `focus`, and a palette update.
- `close`. uniterm sends this lifecycle event, and each applet owns its response, per ADR-05. uniterm keeps no closed
  applet alive. An applet that keeps work going after close owns its bound and a visible indicator.
- `isRunningSomething` and `runningLabels`. Closing a pane, a window, or the app asks first when an affected pane is
  running something, and the dialog names it.
- `describe()`, an inert description with a type and a per-type version. Undo and layout restore both rebuild the
  applet from it, in the same place. Undo is not a snapshot of running state. An applet that wants undo to bring back
  more saves it in its description. ADR-03 says restoring it never runs a program the user did not ask for. ADR-06
  says the applet owns its payload and its version. It upgrades its own older versions, and bumps the version on any
  change an older build cannot round-trip. A description this build cannot read is kept byte-for-byte.

Original question for the canvas: a description likely holds the drawing, or the commands that made it. When a
program drew it, restoring must not run that program again.

Decision: the committed scene lives in a sidecar file beside the layout, one per canvas, and the description names it.
The layout file stays small, and a layout save never encodes the scene. A relaunch brings the scene back from the
sidecar as inert data. Undo of a closed pane carries the committed scene in the description's in-memory undo part, as
the terminal and the map do, so it works in a second instance and never reopens a stale scene. Restoring never runs the program that drew it, per ADR-03. "When the sidecar is written
and removed" settles its timing.

Amended 2026-11-27; see Decision Log.

Rationale: keeping the scene for undo only would lose it after a relaunch, which defeats a restore. Putting the scene
in the layout file would grow every save and encode the scene on the main thread at each one, the cost UTERM-052 and
UTERM-059 remove for the browser and the terminal. The terminal already keeps shell scrollback in a store of its own.

**Decided by:** user, 2026-11-27

### When the sidecar is written and removed

Original question: when the sidecar is written, and when a closed pane's sidecar goes away.

Decision: a canvas writes its sidecar on the timing the layout saver uses. A write waits for a quiet second and is never
more than 10 seconds late. One write is in flight at a time, the newest scene wins, and each write is atomic. Pending
writes flush at quit, before the layout lock is released. A crash loses at most the last few seconds of drawing.

A sweep removes sidecars, at launch and again at quit after the final layout save. The quit sweep runs only when that
save reached the disk. It reads and removes nothing past 64 layout files, 32 MiB of them together, or 4,096 names in
the canvas folder, and the next launch's sweep does the full work. Only the instance that holds the layout lock runs it. The sweep keeps every sidecar that the current layout or any kept-aside layout names. It deletes
nothing when any layout, or any canvas description in one, cannot be read.

A sidecar's format version follows its description's version, and a format change writes a new file name, so an older
build never overwrites a newer sidecar. A sidecar this build cannot read, whatever its description says, is kept
byte-for-byte and never overwritten. The pane shows a notice and takes no commits until a build that can read it runs.
A pane whose description this build cannot read is kept as bytes, per ADR-06 and ADR-18.

Amended 2026-11-27 and 2026-12-14; see Decision Log.

Rationale: deleting a sidecar when undo can no longer reopen its pane needs a hook no applet has. It can also race the
debounced layout write. A sweep that counts only the current layout would delete sidecars that an older build cannot
see named, or that a set-aside layout still names. Writing at quit only would lose every scene since the last quit on a
crash.

**Decided by:** user, 2026-12-14

### Connectors whose shapes go away

Original question: what happens when a program removes a shape a connector names, or replaces the layer that holds it.

Decision: a commit is refused when the scene it would produce holds a connector that names a shape the scene lacks. The
error names the connector and the missing id. The check runs on the resulting scene, so removing a shape and its
connectors in one commit is fine, and the order of changes inside a commit is free. The Janet module's remove-node
stages the removal of the node's connectors in the same commit.

Shape ids are unique across the whole scene, not per layer. A connector may name shapes in any layer. A connector may
not name another connector, and the error names it.

Rationale: refusing keeps every committed connector pointing at real shapes, and nothing is removed behind a program's
back. The module gives scripts the cleanup for free. Exec drivers remove connectors themselves, guided by the error.
Edges usually sit in a layer below their nodes, so connectors cross layers. A connector between connectors has no
defined outline.

**Decided by:** user, 2026-11-27

### Automatic layout

Original question: whether the Janet diagram module also places nodes and routes edges on its own, given only nodes and
edges.

Decision: the module offers a layered layout. It places nodes in ranks, top to bottom or left to right, using measured
node sizes, and routes each edge through bend points. Connectors take optional waypoints for those bends, so a laid-out
edge still follows its nodes when the program moves them. The layout runs in the script, in Janet, not in uniterm.

The first check of the layout's milestone measures a 200-node, 300-edge layout's time and memory in the vendored Janet
build under the default sandbox. If it is too slow or too large, the layout waits, and the module ships without it.

Rationale: a Janet script cannot run a layout tool, since its sandbox denies subprocesses. Exec drivers can already run
one. Without waypoints, an edge that spans several ranks would cross the nodes between them.

**Decided by:** user, 2026-11-27

### A new run meets the scene of an earlier run

Original question: a relaunch or an undo brings a canvas back with its scene, and a driver that exits leaves its scene
in a live pane. A new run that adds an id the earlier scene holds would get an error.

Decision: the scene of a run that has ended stays visible, marked as from an earlier run. Its shapes are not clickable.
The next run's first commit replaces the whole scene, its extent and layer order included. Reads such as measuring text
or waiting for clicks change nothing. The same rule covers a relaunch, an undo, Run, and Restart.

A run is a grant. The scene has one owner: the grant whose commit made it. While the owner is live, a commit under any
other grant is refused with an error that names the owner, and clicks go to the owner. Once the owner has ended, a
commit under another grant is a new run's first commit. Two programs cannot draw on one canvas together.

Amended 2026-11-27; see Decision Log.

Rationale: one run owns the scene at a time, so ids from different runs never mix. The pane never goes blank before
the new run commits. A run's first command is often a read, so clearing on it would blank the pane early. Letting a run
inherit the scene would hand state silently from one program to the next.

**Decided by:** user, 2026-11-27

### Clearing the scene

Original question: whether programs and the user can clear a whole canvas.

Decision: the command set has a `clear` command. It stages the removal of every shape and layer, and returns the scene
to a fresh canvas's state. It lands with the next commit, so a clear and a redraw make one revision. Within a commit,
an add after a clear checks against the staged scene, and the scene bound counts the scene the commit produces.

The user has a Clear Canvas command in the palette and a menu, like the map's Clear File Pins. It does what a
program's `clear` and commit do. The empty scene is saved through the usual sidecar write, never by deleting the file.
Undo brings the cleared scene back until the next commit. A live program's next command after a user's clear fails
with an error that says the user cleared the canvas, and its staged changes are discarded.

Rationale: an immediate clear would show a blank or half-built scene during a redraw. Deleting the sidecar would race
the sweep and give a false notice on relaunch. Undo past a later commit would wipe a live program's newer drawing.

Amended 2026-12-13; see Decision Log.

**Decided by:** user, 2026-12-13

### Background and theme colors

Original question: whether the scene declares a background, styles name theme colors, or both.

Decision: any color in a style may be one of uniterm's theme tokens, such as `peach` or `text`, using the names the map
already takes. Token colors follow the pane's light or dark appearance and redraw when it changes, with no program
involved. Literal colors are allowed too. A scene that uses any literal color must declare a literal background, or
its commit is refused with an error that says so. The background is the theme's `base` unless the scene declares one.
When the scene declares a literal background, theme tokens resolve to the light or dark flavor that suits that
background's brightness, not the app's appearance.

Rationale: tokens keep a drawing readable in both appearances, as every other applet does. Literals let a program draw
exact colors, such as a color scale. Requiring a literal background with literal colors turns the invisible case, such
as black strokes on a dark pane, into an error.

**Decided by:** user, 2026-11-27

### How a program gets its export

Original question: a program's SVG export needs a way to reach the program.

Decision: the export command returns a handle, and the program reads the SVG in chunks, the way UTERM-054 returns a
program's pane capture. The export stays within that route's per-result cap, and needs no file-write power.

Rationale: a reply inline would refuse any scene whose SVG passes the reply cap. Writing to a folder would need a
sandbox power for scripts and a write scope exec drivers do not have.

**Decided by:** user, 2026-11-27

## Design Decisions (Open)

None.

## Risks

- **The drawing command set grows into a large contract** — likelihood: medium, impact: medium.
  Mitigation: the M1 set is fixed in "The shape vocabulary", and transforms and gradients wait for a caller. The command schema stays at
  version 0 until uniterm's maintainers declare it stable. Changes land in place, and an older message is read with its
  old meaning or refused, never reinterpreted.
- **The sidecar sweep deletes a live scene** — likelihood: low, impact: high. An automatic delete has no recovery, and a
  naming bug would empty a canvas the user wanted.
  Mitigation: the sweep keeps every sidecar any layout on disk names, deletes nothing when a layout cannot be read, and
  runs only in the instance that holds the layout lock. M5 checks each case.
- **The sidecar is a new stored format** — likelihood: medium, impact: medium. Builds read each other's sidecars across
  upgrades and downgrades.
  Mitigation: its version follows its description's version, and a build keeps what it cannot read byte-for-byte.
- **Canvas schema changes at version 0 break deployed drivers** — likelihood: medium, impact: low. The exec wire and
  ScriptWire both carry the schema, and a change lands in place.
  Accepted: the project keeps every external version at 0 until its maintainers declare it stable. An older message is
  refused by name, never reinterpreted.
- **The shared command-schema case changes dispatch for every applet** — likelihood: low, impact: medium.
  Mitigation: the case is additive, and every applet's existing command tests run against it in M1.
- **In-flight proposals shift under the canvas** — likelihood: medium, impact: low. UTERM-054's capture capability and
  UTERM-051's off-main restore step are accepted but not built.
  Mitigation: M1's screenshot check and M5's off-main read name them, and each waits on its proposal's milestone.
- **Sidecars pile up while a kept-aside layout is unreadable** — likelihood: low, impact: low. A build keeps every
  `layout.kept-N.json` copy for good. It keeps a copy because the copy could not be read, came from a newer build, or
  kept crashing. Once any kept copy cannot be read, the sweep deletes nothing more, so closed canvases' sidecars pile
  up for good.
  Accepted: disk use grows without a bound, and nothing a layout might name is ever deleted.
- **The layered layout is too slow in Janet** — likelihood: medium, impact: low.
  Mitigation: M7's first check measures it, and the user decides whether the layout waits.

## Milestones

### M1: The scene, staging, and the command schema

**Status:** DONE

- Run and Restart give an exec driver a new grant, and a script's rerun gets a new grant. This is checked first
- A pane can run the canvas applet, and `open-pane` can start one
- A program draws lines, rectangles, circles, ellipses, paths, text, and connectors with end markers and waypoints on it
- Shared dispatch refuses a field that does not belong to a shape's type, by name, through the new schema case
- Shapes sit in named layers. A program adds, updates, and removes shapes by id, and replaces a whole layer. Adding an id
  the scene holds, or changing one it lacks, is an error
- Z-order is insertion order within a layer, and layers draw in the order the scene states
- Changes staged over several commands show at once on a commit, and the user never sees a half-built scene. An extent
  change lands with its commit
- The program declares the extent, and the drawing keeps its proportions when the pane resizes
- The scene and its description have a size bound. A program that draws past it gets an error that names the bound
- A command that passes its bound is refused as that one request, with an error that names the bound. For a Janet script
  the bound is 32 KiB of arguments. For an exec driver it is an eighth of the 1 MiB frame. Nothing is cut or dropped. A
  driver line past the frame ends the driver with the exec wire's "line longer than" error
- Staged changes past the staging bound are refused by name, and an in-place update of a scene near the scene bound
  commits
- A second live grant's commit is refused with an error naming the scene's owner, and clicks go to the owner
- The user pans and zooms the view by dragging and with the scroll wheel
- The pane screenshot from UTERM-054 captures a canvas pane, for the user and for a program with the capture power
- A commit whose resulting scene has a connector naming a missing shape is refused, and the error names both. Removing a
  shape and its connectors in one commit succeeds
- A connector that names another connector is refused by name, and a connector may join shapes in different layers
- A scene from an ended run shows marked as from an earlier run, is not clickable, and is replaced whole by the next
  run's first commit. A read from the new run changes nothing
- A staged `clear` and a redraw land as one revision. Clear Canvas empties the scene, undo restores it until the next
  commit, and a live program's next command fails with an error naming the user's clear
- Theme tokens on a declared literal background resolve by that background's brightness
- Token colors redraw when the appearance changes. A scene with a literal color and no literal background is refused
- A build refuses a shape type or field it does not know, by name

**As built:**

- The first check found a reused grant, and the run fixed it. A driver's commands to its own pane came under one grant
  per pane, the same for every Run and Restart, and the pane never heard that grant end. Each run now has a grant of
  its own, named after the run's owner, and the pane hears it end when the run ends. The pane hears the end after it
  pops out to another window too. A script's rerun already got a new connection, and so a new grant. Tests prove each
  case.
- A revoke does not end the own-pane grant, since a revoked driver keeps its pane. The pane hears of the revoke through
  a hook of its own, which only the canvas acts on, so every other applet behaves on a revoke as it did before. The
  canvas drops the revoked run's staged changes, keeps its scene live and clickable, and fails the run's next command
  once with an error that names the revoke. A trust change that ends a run's reads leaves the canvas alone, since the
  canvas keeps nothing for reads.
- The shared schema's new case is a tagged object, keyed here on `type`. Path walks reach inside the named case. Every
  applet's own command tests ran against it unchanged.
- The exec driver's canvas bound is a field of the command schema that shared dispatch enforces for driver callers.
  It measures the arguments as compact JSON. Other applets declare no bound and are unchanged. The Janet bound is the
  script wire's existing 32 KiB check, whose fixture already covers the refusal by name. The exec wire's frame test
  already covers a line past the frame.
- The scene model, the owners, the staging, the bounds, and the geometry live in a target of their own with no AppKit,
  for M4 and M5 to use off the main thread.
- The description holds nothing at version 1. A restored or reopened canvas starts empty. M5's sidecar bumps the
  version.
- A fresh canvas's extent is 800 by 600 until a program declares one. That is a best guess.
- Rectangles, circles, and ellipses take a label with its text, font, alignment, and padding, as the shape vocabulary
  says. The label draws inside the shape in the theme's text color, clipped to the outline, so it is part of the shape
  for clicks and connectors. Its lines sit in the middle of the box, and alignment places them across it. The padding
  defaults to 4 and the alignment to the middle, as best guesses. The `fit` field is in the schema, and `fit` set to
  true is refused by name until M3 builds self-sizing. Labels along lines, open paths, and connectors are M3's too,
  and this build refuses a `label` field on those types by name. See the Decision Log.
- Clicks themselves are M2. M1 resolves where a click would go: to the live owner, with the scene point, the revision,
  and the topmost clickable shape. A scene from an ended run resolves to nobody.
- The refusal of a second program's commit names the owner by its grant's text, such as `driver p:… run 3`.
- The command set has a `status` command beyond the proposal's. It reports the revision, the shapes, the layers, the
  extent, whether the caller owns the scene, whether it is from an earlier run, and what the caller has staged. See
  the Decision Log.
- Beyond the checks, the View menu has Zoom In, Zoom Out, and Zoom to Fit on Command-plus, Command-minus, and
  Command-0, and the arrow keys pan, so the keyboard reaches what the drag and the wheel do. An empty canvas says how
  it gets a drawing. See the Decision Log.
- The launcher lists Canvas last, after the REPL, so no other entry's Command-digit moves. Canvas takes Command-9.
- A badge over the view widened a narrow pane to fit its text. A capture test caught it before it shipped, and the
  badges now wrap instead.

### M2: Clicks back to the program

**Status:** DONE

- A click on a clickable shape reaches an exec driver as an event, with its scene position, the revision, and the
  shape's id
- A Janet script receives the same click through the canvas command that waits for clicks
- Only a program holding a grant over the pane receives clicks
- Clicks wait in a bounded queue, and the program learns how many were dropped
- A drag or scroll pans and zooms, and sends no click

**As built:**

- A click goes to the program whose commit made the scene, while it runs. It carries the point in the scene's own
  coordinates, the revision, and the id of the topmost clickable shape there. A click on the live scene that hits no
  clickable shape still goes, with no shape, since "Interaction" gives every click a position. A scene from an earlier
  run takes no click. A click on a connector names the connector.
- An attached exec driver gets each click as a `click` event, declared in the canvas schema at 0.0, only when its run
  owns the scene. Event sinks now say which grant their receiver commands the pane under, so a driver attached to a
  canvas whose scene a script drew never hears that script's clicks.
- Every program, driver or script, also gets its clicks through `next-clicks`, a read that may wait. It takes an
  optional cursor and an optional `timeout-ms`, from 0 to 30,000 and 10,000 by default. It answers with the clicks, the
  new cursor, and the count dropped after the caller's cursor. With no cursor, or cursor 0, it reads from the oldest
  click kept, so a click between the first commit and the first read is not lost. A cursor past the newest click is a
  bad argument. The read hears a user's clear or a revoke once, as every command does. The end of a read grant leaves
  it waiting, since the canvas keeps nothing for reads.
- The owner's queue starts at its first commit and keeps 64 clicks, dropping the oldest. A reply carries at most 64. A
  program that owns nothing is refused with `not-owned`, and the error names no other program. Only the owner has a
  queue, so a second live program never sees the owner's clicks.
- A waiting `next-clicks` fails when its run ends, when the pane closes, and on a revoke, per ADR-11. For an exec
  driver, the revoke's failure names the revoke and counts as the run's one notice of it. The revoked driver's scene
  stays live, so its clicks go on queuing. A revoked script's grant ends instead, so its waiting `next-clicks` or
  `read-result` fails as `notFound`, "the program's run ended". See the Decision Log.
- A press that moves 3 points or less before it lets go is a click. Past that it is a drag, which pans from where it
  began and sends no click. A tremor under 3 points no longer pans. A Control-click, the context-menu gesture, sends
  nothing. The wheel, a pinch, and the arrow keys send nothing.
- Tests prove each check through shared dispatch with a hand-fired timer. A real exec driver gets the event over the
  exec wire and redraws on it. A real Janet script in the helper waits for a click and reads it. The perl driver
  fixture gained commands held for a click on a named shape.
- `CanvasUITests` holds two UI tests for clicks: one clicks a shape and waits for the driver to redraw, and one checks
  that a drag before a click sends none. Both passed in the run's later UI checks. When the screen unlocked,
  `CanvasUITests` passed 8 of 9 tests, these two included, and `ExecPaneUITests`, `ScriptRunUITests`,
  `ScreenshotReviewUITests`, and `LauncherUITests` passed 75 of 75. After M4's fix, `CanvasUITests` and
  `CommandPaletteUITests` passed 32 of 32, these two included.
- M3 builds labels along lines, open paths, and connectors. Clicking one must count as clicking its shape, so M3 makes
  those labels part of the shape's hit test.

### M3: Text measurement and self-sizing

**Status:** DONE

- A program measures a list of strings, each with a font and an optional wrap width, and gets each one's width, height,
  and baseline in scene units in one reply
- A line, open path, or connector label sits at its fraction along the shape and follows a bent connector's route
- A rectangle, circle, or ellipse with a fitted label sizes itself to it, with its padding, and refits when the label
  changes
- A program reads a shape's computed bounds while the shape is still staged
- Measuring and drawing use the same font fallback

**As built:**

- `measure-text` is a read that answers at once. It takes up to 256 strings, each with its text, an optional font, and
  an optional wrap width of at least one scene unit. A string with no font takes the label's default font. Each answer
  has the width, the height, the first baseline from the top, the line count, and the text of each line, in the order
  asked. A wrapped line drops the spaces at its end. The lines joined with line breaks measure the same with no wrap,
  so a program can draw what it measured as a text shape. It hears a user's clear or a revoke once, as every command
  does. See the Decision Log.
- One text layout serves `measure-text`, fitting, labels, text shapes, clicks, and drawing. It breaks at each line
  break of any kind, and at a wrap width where Core Text's typesetter suggests. Every line takes the same height: the
  largest ascent and descent of any line, each at least the font's own ascender and descender, plus a leading of a
  fifth of the font size. Core Text's font fallback picks the font for a character the font lacks, and a test shows a
  string of Latin, CJK, and an emoji measures as wide as a Core Text line and draws inside the box it measures.
  Layouts are kept in a cache bounded by entry count and by bytes, since a click tests every clickable label and a
  redraw lays out all the text. This changes M1's drawing slightly. See the Decision Log.
- A text shape now draws every line of its text, not one line. The anchor's y stays the first line's baseline, as M1
  defined it. Each later line sits one line height below, and each line sits by the alignment at the anchor's x. Its
  box, which clicks and connectors use, holds every line with the leading. See the Decision Log.
- A label along a line, an open path, or a connector takes a fraction, from 0 to 1 and the midpoint by default, a
  signed offset, an optional background, and the padding the inside label has. Its middle sits at the fraction of the
  shape's length, moved by the offset to the left of the way the shape runs, so a positive offset sits above a line
  drawn left to right. A curve counts as 16 straight steps, and a path's move between pieces adds no length. A
  connector's label follows its route through the waypoints, and moves when a shape it joins moves, since its place is
  worked out on each use. It draws after its shape, background first, then its text in the theme's text color, and is
  clipped only to the extent. A label background in a literal color needs a literal scene background, like any other
  literal color. See the Decision Log for the offset's sign and the extra fields.
- The schema gives the inside label and the label along a shape different fields, so `fit` or `align` on a line's
  label, or `fraction` on a rectangle's, is refused by name. A label on a path with a close segment is refused by name.
- A click inside the padded box of a label along a shape counts as a click on its shape, whether the label has a
  background or not. The shape's own box, which a connector meets, leaves the label out.
- A fitted shape takes its size from its label's lines with no wrap, plus the padding on each side, each length rounded
  up. A rectangle keeps its origin and takes that size. A circle and an ellipse keep their centers and pass through the
  padded box's corners. A shape's size fields became optional in the schema. A fitted shape that also names a size
  field, a shape not fitted that leaves one out, and an ellipse with one radius are refused by name. See the Decision
  Log.
- The fit runs as a shape is decoded, before `add`, `update`, or `replace-layer` stages it. The staged shape keeps the
  size it was fitted to and its `fit` flag, and refits whenever a program sends it again. The staging and scene bounds
  count the fitted size. The size refusals above run in the same decoding, so a refused shape stages nothing, and the
  rest of its command stages nothing either. For M5: a stored fitted size reflects the fonts
  of the build that fitted it, so loading a sidecar should refit fitted shapes. See the Decision Log.
- `bounds` is a read that takes up to 1024 ids and answers with each shape's box in the scene the caller would commit,
  staged and fitted shapes included, while the pane still shows the last commit. A shape with a label along it also has
  the label's padded box. An id that scene lacks is refused by name. So is a connector whose end is missing or is a
  connector, and a shape with no box, so a reply never carries a number that is not finite. A program that does not own
  the scene reads a fresh canvas. See the Decision Log.
- A Janet script's `measure-text` reply is proven in the helper, by a script that prints how its sizes relate.
- The scene model's fixed measure, which model tests use, breaks lines only at the line breaks the text holds. Only the
  fonts' measure wraps.
- `CanvasUITests` gained a test that clicks a connector's label and waits for the driver to redraw. It was not run in
  this milestone. It passed in the run's later UI checks: in `CanvasUITests`' 8 of 9 once the screen unlocked, and in
  `CanvasUITests` and `CommandPaletteUITests`' 32 of 32 after M4's fix.

### M4: Export the scene as SVG

**Status:** DONE

- The user exports a canvas's whole scene as an SVG file from the palette and from a menu
- The exported file draws the same shapes, styles, z-order, and extent as the pane, opened in a browser
- A label that holds markup, such as `</text><script>`, comes out escaped, and the file runs no script
- The file holds no shape ids
- Text names its font with a generic fallback family
- A program's export returns the same SVG the user's export writes, read in chunks through a result handle
- Theme tokens resolve to the appearance in use at export, and the background is painted across the whole extent

**As built:**

- Export as SVG… sits in the Canvas menu and the palette. It is on whenever no export runs. An empty scene writes its
  background alone, as a program's export of one does. It takes the committed scene, then asks where the file goes,
  suggesting Canvas.svg on the desktop. It then streams the file into a temporary file beside the target, off the main
  thread, and swaps it in. It says so in the status bar. A cancelled panel builds and writes nothing. A failed write
  says the earlier file is unchanged. A close during the stream stops it, and leaves no target and no temporary file.
- One generator in the model target writes both exports, with no AppKit, into an output: a bounded buffer for a
  program, and a file stream for the user. The root takes the extent, a background rect fills it, and a nested `svg`
  clips every shape to it. Shapes follow in draw order, each followed by its label, as the pane draws them. Colors read
  `#rrggbb` in the flavor the pane draws with. The shape's opacity multiplies into each fill and stroke opacity, as the
  pane's alpha does. Strokes join round, and an unfilled or open shape writes `fill="none"`.
- A translucent declared background is blended over the appearance's mantle, which the pane shows under it, and both
  the pane and the file paint the opaque blend. Theme tokens on such a background now resolve by the blend's
  brightness, not the background's own color. This changes M1's token rule slightly. See the Decision Log.
- A label inside a shape is clipped to its padded box by a nested `svg`. A circle, an ellipse, or a rounded corner that
  cuts that box also clips it through a `clip-N` path. Those generated ids are the file's only ids, so no shape id or
  layer name reaches it. A scene of rectangles with square corners and lines has no id at all.
- Program strings reach the file only as escaped text content. A character XML forbids becomes U+FFFD. The file has no
  DOCTYPE, style, script, foreign object, link, or event attribute. A test parses a file of hostile labels, ids, and
  layer names, and finds each string back as text.
- Each text line is one `text` element, anchored at its line's start, middle, or end, so a reader's own fonts keep the
  alignment. The font names a generic family last: `sans-serif`, `monospace`, or `serif`. Markers moved into the model,
  and the pane and the file draw the same figures.
- The user's export has no size bound. A test writes a file past 16 MiB that parses whole, and shows the stream holds
  under 1 MiB of it at once. A program's export stops at 16 MiB, the most one kept result may hold. Its generator stops
  at the first element past the bound and builds nothing more, and the read is an error that names it. A test shows
  20,000 plain shapes fit. See the Decision Log.
- `export-svg` snapshots the committed scene and answers at once with a handle. Only the scene's live owner may export.
  Any other program gets `not-owned`. The file builds into an applet-owned result store, which shares the window's
  budget: 16 handles on the pane, and the per-result and per-run byte caps. A build in flight holds the per-result
  bound back from the run's budget until its file is done, so an export the budget cannot take is refused as busy
  before it starts. `read-result` reads a chunk at the caller's ceiling, with the offset and the total, and waits while
  the file builds. `discard-result` frees a handle. The export commands hear a user's clear or a revoke once, as every
  command does. See the Decision Log.
- The owner's driver also hears an `export-finished` event, as ADR-11 asks of a result under a handle. The schema stays
  at 0.0, and the new commands and event land in place.
- A handle ends at run end, at a revoke, and at close. Each cancels the build and fails every waiting read.
- Tests prove each check through shared dispatch, a program's file matching the user's byte for byte for both kinds
  of program. A real driver exports over the exec wire and reads two chunks, through a new `canvas-export` mode of the
  perl fixture. A real Janet script exports and reads several chunks.
- `CanvasUITests` gained a test that exports through the Canvas menu a label holding `</text><script>`, and parses the
  file. Its first UI run failed while the other eight `CanvasUITests` passed. The shared planting helper waited for
  "1 shapes", and the view names one shape in the singular. The helper now spells the count as the view does. After
  the fix, `CanvasUITests` and `CommandPaletteUITests` passed 32 of 32. That run held the fixed test and
  `CommandPaletteUITests`'s new test that runs Export as SVG… from the palette.
  The planting helpers moved into an extension in `CanvasUITests.swift`, which both classes use.
- That a browser draws the file as the pane does is left as a hand check. No test opens the file in a browser.

### M5: Persist the scene in a sidecar

**Status:** DONE

- A canvas's committed scene comes back after a relaunch from its sidecar, and after an undo from memory, marked as from
  an earlier run, and restoring runs no program. Undo works in a second instance
- A crash loses at most the drawing from the last 10 seconds
- A sidecar that the current layout or a kept-aside layout names is never swept. When any layout cannot be read, the
  sweep deletes nothing
- An older build keeps a newer canvas and its sidecar byte-for-byte, and the newer build shows the scene again
- A sidecar this build cannot read, beside a description it can, is never overwritten, and the pane takes no commits
- A second instance writes no sidecars
- A description whose sidecar is missing restores an empty scene with a notice
- The sidecar is read and written off the main thread

**As built:**

- The scene lives in `canvas/<UUID>.v2.json` beside the layout file, in a folder private to the user. The canvas makes
  the UUID. It names no file until its scene first changes in the instance that holds the layout lock. The description
  is now version 2, with the payload `{}` or `{"sidecar": "<UUID>"}`. A version 1 description still restores, as a
  canvas with no file. See the Decision Log.
- The file holds the extent, the background, and the layers in draw order, an empty layer included. Each shape is
  written as a program writes it to `add`, and a fitted shape also keeps its size. Reading checks each shape through
  the canvas schema and the command decoding, then the whole scene through the commit's own check. A file that fails
  any check is unreadable as a whole. Fitted shapes are refit with this build's fonts after the check, as M3 asked. A
  file past 16 MiB is never read. A test shows the largest committable scenes write under that bound, and another
  pins the file's form. See the Decision Log.
- The first change makes the name and tells the host at once, so the layout names the file on the layout saver's own
  timing. Commits, Clear Canvas, and its undo feed the writer, and a clear writes the empty scene. The writer keeps
  the layout saver's timing, which became one generic saver for both. A close and the quit start the pending write.
  Quit also writes again each scene whose last write failed, and waits for every write before the lock goes. A canvas
  that undo reopens takes the closed one's writer, so two writes of one file never run at once.
- Undo carries the scene in the undo part, and the reopen reads no file, in a second instance too. In the instance
  that writes, a reopened canvas writes its scene back, since a tidy may have removed the file while the pane was
  closed. The saved description never holds the scene.
- A restored scene shows as from an earlier run, at revision 1, with no owner, so no click goes anywhere. A missing
  file restores an empty canvas with a warning. A file this build cannot read locks the pane. Staging, commits, and
  Clear Canvas are refused with an error that names the reason, and the pane shows a warning and a "Scene not loaded"
  segment. A newer build's file for the ID, with none of this build's version beside it, counts as unreadable. A
  locked pane carries no undo part, so a reopen reads the file again and stays locked. See the Decision Log.
- A name the canvas made that is already taken on disk when its first write runs is never written. The canvas drops
  the name, makes another, and writes again, up to four names in all. When every one is taken, it names no file,
  writes no more, and warns. The pane keeps taking drawing either way. A taken name stays refused for the run, so a
  closed canvas that undo reopens under it takes a new name too. See the Decision Log.
- An app-wide maintenance hook lets an applet keep files beside the layout, which the sweep needed. Only the instance
  that holds the layout lock calls it. It turns writes on before any applet is built, and off wherever the lock goes,
  a launch that ends early included. The launch sweep runs off the main thread once the saver starts. See "ADR
  Deviations" for ADR-05.
- Quit tells the applets, saves the layout, and waits for the save. It stops the launch sweep without waiting for it,
  which waits at most for one removal under way. It then finishes the scene writes, sweeps only when that final save
  succeeded, stops the writes, and lets the lock go. The quit sweep runs on the main thread, so it names its bound, as
  ADR-08 asks. It reads at most 64 layout files holding 32 MiB together, and looks at most at 4,096 names in the
  canvas folder. Past either bound it reads nothing and removes nothing, and the next launch's sweep does the full
  work. The scene writes it waits for are at most two for each canvas. See the Decision Log.
- The sweep reads every layout file: the current one, each `layout.kept-N.json`, and each older build's
  `layout.aside-N.json`. It walks them as raw JSON and decodes only canvas payloads. It removes nothing when it cannot
  be sure it saw every canvas description: an unreadable or newer file, a kept window or node, a member or node kind
  this build does not know, a pane with no type, or a canvas description it cannot read. It keeps every version of a
  named ID, and an unnamed file of a version newer than this build's. It touches only names of the scene file's own
  form. It never removes the file of an ID this process holds a writer for or wrote this run, checked under the lock
  that guards that set just before each removal. At launch it spares files newer than the launch, and removes the
  temporary files a crash left, never this process's own. See the Decision Log.
- `CanvasUITests` gained a test that draws, quits, relaunches over the same layout folder, and sees the scene and the
  Earlier run segment. It was not run in this milestone. A later fix made the test expect a quit that asks
  nothing for a driver, per UTERM-008's 2026-11-20 decision. After that fix, `CanvasUITests` passed 10 of 10, the relaunch test
  included.

### M6: The Janet diagram module

**Status:** DONE

- A script creates shapes through the module and gets their ids back
- A script connects two shapes by id with an arrowhead, and the edge follows when a shape moves
- Removing a node through the module removes its connectors in the same commit
- One module drawing call is one committed revision
- Ids the module makes never collide with ids a script writes by hand. A hand-written id may not start with `~`, which
  the module's ids start with
- Re-evaluating a drawing in the REPL, which keeps one grant, redraws through the module without an id error

Amended 2026-12-13; see Decision Log.

**As built:**

- `(import uniterm/canvas)` finds the module built in, from a script, a controller package, and the REPL. A packaged
  file of that name never runs. The module runs over `send-command` alone, so it holds no host access of its own. Its
  names and its prefix are in the Decision Log.
- Each call changes the diagram's model, then sends what changed since the last commit, then one commit. A moved node
  goes alone as an `update`, and the canvas reroutes its connectors. A batch sends only its net change. The staging
  half and the commit half are apart, with an empty place step before staging, for M7's layout to fill. M7 later moved
  that step to after the nodes are staged, since a fitted node has no size until then. See M7's As built.
- Module ids carry a reserved `~` prefix, and the canvas schema is unchanged. See the Decision Log.
- A diagram redraws the pane whole, from a `clear`, on its first call and after a failure. A new diagram on a pane
  supersedes the older one. See the Decision Log.
- A call that fails puts the model back as it was and raises the error as it came. See the Decision Log. A read marks
  the diagram for a redraw only when its failure may have left the canvas out of step. `box` is refused inside a batch
  of the same diagram. See the Decision Log.
- A call that never finished leaves its snapshot behind, and the next call restores it and redraws whole. A test
  reaches that path with a fiber that yields inside a batch and is never resumed, and another with a commit whose
  reply comes back interrupted. No test sends Ctrl-C mid-call, which takes the same path.
- `remove-node` sends one `remove` of the node and every connector that joins it, each once, a loop to itself
  included. A redraw refuses a connector to a shape added by hand. See the Decision Log.
- Shapes are packed into commands by their exact JSON size, from a size function that no import or binding exposes to
  a script. Each command stays at or under 32 KiB and 4096 entries, and the call still commits once. A shape that
  cannot fit one command is refused by name before anything is sent. The canvas's staging refusal reaches the script
  intact, and a later, smaller call recovers. A diagram past the staging bound cannot be redrawn. See the Decision Log.
- The lint counts each helper as a sent command under every way to import the module. It resolves a name against
  every bundled module before calling it unknown, so two modules under one prefix both resolve. A test checks the
  lint's list against the module's exports.
- Tests prove each check in the shim against a stand-in canvas, a test with the collector forced while the helpers
  install included. A real script draws on a real canvas through the helper end to end: ids, a connector whose box
  changes when its node moves, a removal, hand-written ids, a redraw, and a drawing past 32 KiB in one revision. A real
  REPL helper redraws a drawing twice against a stand-in canvas that refuses a repeated id.

### M7: Layered layout

**Status:** DONE

- A 200-node, 300-edge layered layout runs in the vendored Janet build under the default sandbox, with its time and
  peak memory recorded in the As built block. When they are too high, the user decides whether the layout waits
- The module lays out a graph top to bottom and left to right on measured node sizes
- An edge that spans several ranks bends through waypoints and crosses no node between them

**As built:**

- The first check ran in the shim, under the default sandbox, against the stand-in canvas: 200 nodes of mixed shapes
  with fitted labels, and 300 random edges, loops to themselves and repeats included, laid out with the graph in one
  batch. In a build that optimizes Swift and the vendored C, the wall time was 0.100 seconds at the median and 0.101 at
  most, over five runs. The VM held 6,899,136 bytes at its peak, about 6.6 MiB. The same graph drawn with no layout
  peaked 1,982,720 bytes lower, which is the layout's own share. The debug build that `make test-package` uses took
  0.293 seconds at the median and 0.295 at most, with the same peak. Both are far under the run's threshold of 2 seconds or
  64 MiB, judged by the most of five runs, so the layout ships. The time leaves out the real canvas's round trips. The
  full numbers, the build flavors, the bend-point count, and the staged bytes are in the Decision Log.
- `make canvas-layout-cost` repeats the measurement. It builds with `-Xcc -O2` as well as `-Xswiftc -O`, since the
  Swift flag leaves C unoptimized, in a scratch path of its own. It prints whether the C was optimized, from a witness
  the CJanet target compiles. The allocator wrapper gained a peak mark for it. See the Decision Log.
- `canvas/layout` asks for a layout of the whole diagram, which the call's one commit carries. It takes `:direction`,
  `:tb` or `:lr`, and `:rank-gap`, `:node-gap`, and `:margin`. It returns the rank, node, and bend-point counts and the
  drawing's size, or nil inside a batch of the same diagram. A layout and a graph in one batch commit once. A failed or
  abandoned call drops its request with the rest of its changes. See the Decision Log for the return value and the
  defaults.
- A drawing larger than the diagram's extent grows the extent to hold it, since the canvas clips to the extent. See
  the Decision Log.
- A layout's flush stages the nodes first, reads their bounds 256 ids at a time, lays out, then sends what the
  placement changed and the connectors, against the shapes it already sent. M6's empty place step before staging is
  gone. See the Decision Log.
- The layout reverses back edges for ranking, ranks by longest path with sources moved down beside their nearest
  successor, puts a dummy node in each rank an edge skips, cuts crossings with barycenter sweeps and then median sweeps,
  and places each rank by the priority method. It works on node indexes in creation order, and every sort breaks its
  ties on an index. Two fresh runs send the same bytes. The same graph made in the same order under other ids, which
  iterate the module's tables in another order, lays out the same. Nodes with no edges line up in the order they were
  made. A graph whose edges are made in another order may lay out differently, since creation order is the contract.
- An edge bends only in the gaps between ranks, and crosses a rank only at its dummy's place, which no node holds. See
  the Decision Log for the routing. A loop to itself gets no waypoints, and repeated edges share one route. A connector
  to a shape added by hand keeps its own waypoints. Every coordinate the layout sets is whole.
- Before anything is sent, a layout bounds the bend points its edges could take. One that could pass the 1 MiB staging
  bound, or make one connector pass 32 KiB, is refused by name as `:bad-argument`, and the next call is not a redraw.
  The bound is reckoned high, and counts each connector's waypoint list from its key. A second, exact check after the
  placement guards coordinates past a million units, and no test reaches it, since the first check refuses every
  layout the tests can build first. See the Decision Log.
- The gaps and the margin are capped at 10,000. A layout whose gaps and margin alone would pass the canvas's largest
  coordinate, 10,000,000, for its ranks and its widest rank, is refused by name before anything is sent. One whose node
  sizes take it past that is refused after the bounds read, before the placement is sent. See the Decision Log.
- A connector takes at most 256 waypoints. A route that keeps more bend points than that is refused by name as
  `:bad-argument`, with the connector and its count. A route's points are known only after the bounds read, so the
  check runs then, on the late path: the nodes are staged, no placement or connector is sent, and the next call
  redraws. A test builds such a route, about 400 points, with a chain of ever wider nodes between two long edges. See
  the Decision Log.
- The module keeps no copy of a canvas or shim bound. The shim defines the command, staging, listing, coordinate, and
  waypoint bounds into the module's scope from its header, and a test holds the header to the shim's and the canvas's
  own numbers. See the Decision Log.
- The layout's source is a file of its own in the CJanet target, run in the canvas module's scope before the module.
  See the Decision Log.
- Tests prove each check in the shim against the stand-in, whose bounds now answer every id from its staged shape. A
  real script lays out on a real canvas twice end to end. One run checks that a long edge bends and that no connector's
  route, as the canvas draws it, passes through a node that is not one of its ends. The other checks three seeded
  random graphs in both directions. The largest has 200 nodes and 300 edges, so the measured size fits the real
  canvas's staging bound too.

## Decision Log

- 2026-10-31: Drafted from the original write-up without an interview. The open questions hold everything undecided.
- 2026-11-01: Added "The applet contract" with context from UTERM-001's implementation.
- 2026-11-27: The user retired the `detach` and `reattach` lifecycle events, and ADR-05 is amended to match. "The applet
  contract" said "`detach`, `reattach`, and `close`. uniterm sends these lifecycle events, and each applet owns its
  response, per ADR-05. On detach an applet pauses audio, video, and alerts at once." It now lists `close` alone.
- 2026-11-27: Review start: 1 milestone, 1 settled decision, 1 risk, no `**Live after:**` lines or row gates; no
  out-of-scope statements. At commit "Retire the applet detach and reattach events in ADR-05 and proposals". The user
  asked to settle the scoping questions first.
- 2026-11-27: Premise check: the problem exists in part. An outside program can show a live SVG through a Markdown file
  in the text viewer. Janet scripts have no diagram path, and no applet takes drawing commands or reports clicks.
- 2026-11-27: The Motivation said the canvas "is also a building block for the presentation example in UTERM-004." The
  presentation became UTERM-025, which shows slides in the text viewer, so the clause was dropped. The Motivation now
  records what programs can show today.
- 2026-11-27: Settled the boundary as document versus scene. Viewers show documents, sent or opened, and the canvas
  shows scenes built from drawing commands. Charts stay out of scope. Weighed: a boundary by where content came from, a
  canvas that also takes chart specs, SVG in the image viewer instead, and retracting the canvas.
- 2026-11-27: Added an M1 check that the scene and its description have a size bound.
- 2026-11-27: Settled interaction. Clicks go back to the controlling program as exec events, or through a waiting
  canvas command for Janet scripts, with a bounded queue. Weighed: exec drivers only; clicks plus hover, drag, scroll,
  and keys; and view only.
- 2026-11-27: The user corrected the boundary decision's wording. It said drawing commands come "over the existing
  applet-command and event channels that Janet scripts and exec drivers already use." Janet scripts have no applet-event
  channel, so it now names the command channel alone and points to the waiting commands in "Interaction".
- 2026-11-27: Settled the drawing model: a kept scene of program-named shapes in named layers, with staged changes
  shown on commit. Weighed: a kept scene without commits, a display list, and pixels only. Whole SVG documents and
  bitmap shapes fall outside the boundary decision. The M1 check on wire caps now names each wire's cap, since the exec
  wire caps a 1 MiB frame, not 32 KiB of arguments.
- 2026-11-27: The user settled three points from a discussion. Programs pass their own data and JSON is only the wire.
  Shapes are typed, with geometry per type, and the scene model is the source of truth for display and any saved form.
- 2026-11-27 (addition): The user chose connectors in the canvas vocabulary, plus a Janet diagram module that makes
  ids, connects shapes, and wraps commits. The module is a new component.
- 2026-11-27: Replaced the open question "Command format" with "The shape vocabulary", "Text measurement", "Automatic
  layout", and "Saving the canvas". It said "The wire format for drawing commands, and whether it reuses the UTERM-004
  exec format." The wire is now settled as the existing applet-command channel.
- 2026-11-27: The risk's mitigation said "version the command set." That conflicts with the project rule that every
  external version stays at 0 until the maintainers declare it stable, so it now says the schema stays at 0 and changes
  land in place. Added an M1 check that the canvas adopts UTERM-054's pane screenshot, which is optional per applet.
- 2026-11-27: Settled the shape vocabulary: the full M1 set, a declared extent staged with commits, validation by shape
  type through a new command-schema case, a stated z-order, and a background or theme colors. Weighed: the set without
  those fixes, a smaller set without ellipses and paths, and the set with transforms and gradients.
- 2026-11-27: Settled text measurement: a read that measures a list of strings, plus self-sizing shapes whose bounds
  can be read while staged. Weighed: the read alone, self-sizing alone, and no measurement.
- 2026-11-27 (addition): Settled saving: the user exports the scene as SVG, generated from the model, with program
  strings escaped. Weighed: the screenshot only, SVG plus a full-scene PNG, and export for programs too. Added an SVG
  export milestone.
- 2026-11-27: Added the open question "Background or theme colors", the choice the vocabulary decision left open.
- 2026-11-27: Settled what the description saves: the committed scene lives in a sidecar file beside the layout, and
  the description names it. The user rejected undo-only, since it loses the scene after a relaunch. Weighed: undo-only,
  the scene in the layout file, the layout file at quit only, and keeping the scene on the user's request. Added the
  open question "When the sidecar is written and removed".
- 2026-11-27: Settled the sidecar's timing and removal: debounced like the layout saver, flushed at quit, removed by a
  sweep that counts every layout on disk and deletes nothing when one cannot be read. Weighed: each commit with removal
  at close, at quit only, and never removed. Added a sidecar milestone.
- 2026-11-27: Settled connectors whose shapes go away: the commit is refused, and the Janet module's remove-node cleans
  up. Ids are unique across the scene, connectors cross layers, and a connector cannot name a connector. Weighed:
  refusal without module cleanup, silent removal, and a connector that draws nothing.
- 2026-11-27 (addition): Settled automatic layout: the Janet module offers a layered layout with connector waypoints,
  gated on a first-check measurement. Weighed: straight edges only, not now, and layout inside uniterm. The vocabulary
  decision gained connector waypoints; it said "A path is a list of move, line, quadratic, cubic, and close segments."
  with no waypoints. The diagram-help decision's last sentence said "Whether the module also lays diagrams out
  automatically is an open question." Added milestones for the module and the layout.
- 2026-11-27: Corrected the open rerun question. It said the map replaces a layer on a source's first write; the map's
  `add` replaces only the pin with the same id.
- 2026-11-27: Settled the rerun question: an ended run's scene stays marked and unclickable until the next run's
  first commit replaces it whole, with runs told apart by grant. Weighed: inherit with a module clear, clear on the
  first command, and the add error standing.
- 2026-11-27: Settled clearing: a staged `clear` command, and a user Clear Canvas that acts as a clear and commit, saves
  the empty scene normally, and can be undone until the next commit. Weighed: no clear and an immediate clear for
  programs, and no command or an earlier-run-only command for the user.
- 2026-11-27: Settled colors: theme tokens anywhere, literal colors allowed when the scene declares a literal
  background, and the theme's base by default. Weighed: tokens only, tokens and literals with no rule, and one literal
  background. The vocabulary decision's colors sentence now points here; it said "The scene declares a background, or
  styles can name theme colors, so a drawing stays visible on a light or a dark pane."
- 2026-11-27: Coherence review. Reorganized the milestones into seven, so every settled decision has one that builds
  it: the scene and schema, clicks, measurement, export, the sidecar, the module, and the layout. Measurement now comes
  before the module and the layout. Fixed stale text: the boundary and the description decisions still called the
  drawing model and the sidecar timing open, the typed-shapes decision gave rectangles a second form that the vocabulary
  dropped, the risk listed only five primitives, and M1 left out ellipses and connectors. Added UTERM-054 and UTERM-051
  to Dependencies.
- 2026-11-27 (addition): Two settled mechanisms reach outside the canvas, and the review tags them. The command-schema
  case keyed on `type` changes shared dispatch for every applet. The sidecar sweep needs a host hook at launch and at
  quit, since applets have only a per-pane `willQuit`.
- 2026-11-27: The user chose one owner per scene. The rerun decision said "While two grants are live on one pane,
  neither replaces the other's shapes, and the add error stands between them." It broke once one grant exited.
- 2026-11-27: The user chose a canvas bound for exec drivers at an eighth of the frame. The bounds decision now says a
  line past the frame still ends the driver, since the exec reader cannot learn its request id. The M1 check said a
  driver past the 1 MiB frame "gets an error it can act on, not only a closed connection."
- 2026-11-27: The user chose two size bounds, one for the produced scene and one for staged changes. The drawing model
  said "Staged bytes count against the scene's size bound." The clearing decision said "the size bound counts the scene
  the commit produces."
- 2026-11-27: The user chose a label field on rectangles, circles, and ellipses for self-sizing. The vocabulary had no
  label or padding field.
- 2026-11-27: The user chose to keep an unreadable sidecar and leave its pane inert, and a format change writes a new
  file name. The sidecar-timing decision said "A sidecar this build cannot read therefore always comes with a
  description it cannot read." Separate write timers break that.
- 2026-11-27: The user chose undo from memory. The sidecar decision said "Undo and a relaunch both bring the scene back
  from the sidecar as inert data."
- 2026-11-27: The user reworded the version-0 promise. The vocabulary decision said "An older driver keeps working with
  a newer canvas."
- 2026-11-27: The user extended labels to lines, open paths, and connectors, placed along the shape's length.
- 2026-11-27: The user chose to resolve theme tokens by a declared literal background's brightness.
- 2026-11-27: The user accepted the risk that sidecars pile up while a kept-aside layout is unreadable.
- 2026-11-27 (addition): A reason behind SVG export proved false: "A program already holds every shape it sent, so it
  can write its own file." Janet scripts cannot write files under their default sandbox. The user chose to give programs
  the export too. It said "Programs get no export command." Added the open question "How a program gets its export".
- 2026-11-27: The user chose a result handle for a program's export, read in chunks as UTERM-054's captures are.
  Weighed: inline in the reply, and a write into a granted folder.
- 2026-11-27: Risk review. Added risks for the sweep, the sidecar format, schema changes at version 0, the shared
  schema case, in-flight proposals, and the layout's speed.
- 2026-11-27: The user said drag and scroll wheel pan and zoom the canvas view. Added that to the interaction decision
  and an M1 check.
- 2026-11-27: The user set the rule for bounds: a payload over a bound is refused with an error that names it, and is
  never cut or ignored. Added as a settled decision and an M1 check.
- 2026-11-27: Review gate: the user accepted the proposal. No decision earns an ADR.
- 2026-11-28: Scheduled as M1-M7 in queue.md.
- 2026-12-13: Correction of fact. "Clearing the scene" said the user's Clear Canvas is "like the map's Clear Program
  Pins." UTERM-040 removed Clear Program Pins, so it now says "like the map's Clear File Pins." The user approved the
  rewording. Behavior is unchanged.
- 2026-12-13: Correction of fact. The risk "Sidecars pile up while a kept-aside layout is unreadable" said closed
  canvases' sidecars stay "until that layout ages out of the five kept-aside files." Current builds keep every
  `layout.kept-N.json` copy for good, and keep one because it could not be read, came from a newer build, or kept
  crashing. Once any kept copy cannot be read, the sweep deletes nothing more, so sidecars pile up for good. The user,
  asked on 2026-12-13, kept the sweep rule as written and accepted the corrected risk.
- 2026-12-13 (work-queue, best guess): M1's first check found that a driver's commands to its own pane came under one
  grant for every run in the pane, and that the pane never heard that grant end. The run fixed it, so each run is a
  grant of its own, which the rerun decision needs. A revoke leaves that grant live, since the driver keeps its pane.
  Applets hear of the revoke through a hook of its own, which only the canvas acts on: it drops the run's staged
  changes, as "Drawing model" says, and tells the run once. M1's checks are unchanged.
- 2026-12-13 (work-queue, best guess): M1 draws the inside label of rectangles, circles, and ellipses, as "The shape
  vocabulary" says. Its `fit` flag, set to true, is refused by name until M3 builds self-sizing, per M3's check on
  fitted labels. Labels along lines, open paths, and connectors land in M3, per its check on them, and this build
  refuses them by name. The label's padding defaults to 4 and its alignment to the middle.
- 2026-12-13 (work-queue, best guess, addition): The canvas command set gained `status`, which the proposal does not
  list. It is a read that changes nothing, and reports the revision, the shapes, the layers, the extent, ownership,
  the earlier-run mark, and what the caller has staged. It extends the canvas schema at 0.0.
- 2026-12-13 (work-queue, best guess, addition): The canvas gained View-menu Zoom In, Zoom Out, and Zoom to Fit on
  Command-plus, Command-minus, and Command-0, and arrow-key panning, so the keyboard reaches what the drag and the
  wheel do. The proposal names only the drag and the wheel.
- 2026-12-13 (work-queue, best guess): M2 fails a waiting `next-clicks` on a revoke, since ADR-11 says a revocation
  fails pending replies. The failure names the revoke and counts as the run's one notice, so its next command runs. The
  revoked run keeps its pane, and M1 kept its scene live and clickable, so its click queue stays and clicks go on
  queuing for it.
- 2026-12-13 (work-queue, best guess): M2's `next-clicks` with no cursor reads from the oldest click the owner's queue
  keeps, which starts at its first commit. The browser's `next-events` starts from now instead. Here a click between
  the commit and the first read would otherwise be lost.
- 2026-12-13 (work-queue, best guess): M2 refuses `next-clicks` from a program that owns nothing, with `not-owned`,
  instead of letting it wait. It cannot get clicks until it commits, and a wait would time out with no reason given.
- 2026-12-13 (work-queue, best guess): M2's bounds are 64 queued clicks, 64 clicks a reply, and a wait of 10 seconds
  by default and 30 at most, as the text viewer's waits use. A press that moves 3 points or less is a click, and a
  Control-click sends nothing.
- 2026-12-13 (work-queue, best guess): M2 sends a click on the live scene that hits no clickable shape, with no shape
  id, since "Interaction" gives every click a position and a shape id only when it hits one.
- 2026-12-13 (work-queue, best guess): M3 keeps a fitted shape's computed size in the staged and committed scene, with
  its `fit` flag, and refits it whenever a program sends the shape again. The staging and scene bounds then count what
  the scene holds. The size reflects the fonts of the build that fitted it, so M5 should refit fitted shapes when it
  loads a sidecar. M5's text is unchanged.
- 2026-12-13 (work-queue, best guess): M3 refuses a fitted shape that also names a size field, and a shape not fitted
  that leaves one out, each by name. Either way the canvas would have to guess which size the program meant, and
  "Payloads over a bound are refused, never cut" sets the same rule of refusing over guessing.
- 2026-12-13 (work-queue, best guess): M3 fits a shape to its label's own lines, with no wrap. "Text measurement" gives
  the label no wrap width, and a wrap would need a width the fit is meant to find.
- 2026-12-13 (work-queue, best guess): M3's label along a shape takes `fraction`, `offset`, `background`, and the
  `padding` the inside label has, which sets the background box around its text. The offset moves the label's middle to
  the left of the way the shape runs, so a positive offset sits above a line drawn left to right. Text above an edge
  drawn left to right is the common look for an edge label.
- 2026-12-13 (work-queue, best guess): M3's `measure-text` makes a string's font optional, with the label's default
  font when it names none. A program that names a font gets it, as "Text measurement" says.
- 2026-12-13 (work-queue, best guess): M3's `measure-text` answers with each string's line count and the text of each
  line, as `line-texts`, beside its width, height, and baseline. A wrapped line drops the spaces at its end, as the
  layout does. An earlier version of this entry left the line texts out, saying they would grow the reply up to its
  bound. That reason proved false. Each line is a slice of the request's own text, and the request is capped at 128 KiB
  for a driver and 32 KiB for a script, far below any reply bound. Without the lines a program could learn how much
  room wrapped text takes, but could not draw it at the same breaks.
- 2026-12-13 (work-queue, best guess): M3's `bounds` answers with a shape's own box and, for a label along a shape, the
  label's box apart from it. A connector meets the shape's own box, so the label stays out of it, and a program placing
  nodes needs both.
- 2026-12-13 (work-queue, best guess): M3 lays text shapes out with the shared layout that labels and `measure-text`
  use. A text shape with line breaks now draws one line per break, where M1 drew it on one line. Each line takes the
  shared line height, and sits by the alignment at the anchor's x. The anchor's y stays the first line's baseline, as
  M1's "The anchor's y is the baseline" says. The shape's box, which clicks and connectors use, now holds every line
  and the leading, so it is a little taller than M1's. Without this, `measure-text` would answer two lines for "a\nb"
  while a text shape drew one, and a program could not draw what it measured. This changes M1's text drawing slightly.
- 2026-12-13 (work-queue, best guess): M3's shared layout breaks a label at a line break of any kind, so a carriage
  return and line feed is one break. M1 broke only at a line feed. Each line's height also has a floor at the font's
  own ascender and descender, so an empty line keeps its height. This changes M1's label drawing slightly. M1's label
  capture test passes unchanged.
- 2026-12-13 (work-queue, best guess): M4's user export has no size bound, as "Saving the canvas" says the user can
  export the whole scene. It streams the file into a temporary file beside the target and swaps it in, so memory stays
  bounded. A pathological scene can write a large file at the user's request, on the order of 180 MB at most within
  the scene bounds. A program's export keeps the 16 MiB per-result cap that "How a program gets its export" names,
  since it is held in memory, and a test pins the two together. A scene past that cap is refused by name, per
  "Payloads over a bound are refused, never cut". Below the cap, a program's file is the user's byte for byte. An
  earlier version of this entry bounded the user's export at 16 MiB too. That narrowed the user's decision, and the
  review sent it back.
- 2026-12-13 (work-queue, best guess): M4's user export asks for the file before it builds it, and builds straight
  into it. A cancelled panel builds nothing, and nothing waits on a build the user may not want.
- 2026-12-13 (work-queue, best guess): M4 paints a translucent declared background as the pane shows it: blended over
  the appearance's mantle, which the pane draws under the extent. The pane and the file both paint the opaque blend,
  so the file never leaves the extent see-through. An export written in one appearance keeps that appearance's blend.
- 2026-12-13 (work-queue, best guess): M4 resolves theme tokens on a translucent literal background by the brightness
  of that blend, the color the drawing sits on. M1 judged the background's own color and ignored its alpha, so dark
  text could land on a mostly light pane. "Background and theme colors" says tokens follow "that background's
  brightness", and the blend is the background as shown. This changes M1's rule slightly.
- 2026-12-13 (work-queue, best guess): M4's program export holds back the per-result bound from the run's budget while
  its file builds, and the store settles it to the file's size. Without it, 16 builds in flight could each grow toward
  16 MiB against a 32 MiB run budget. An export the budget cannot take is refused as busy before its build starts.
- 2026-12-13 (work-queue, best guess): M4's only ids are generated `clip-N` ids, for a label clipped to a round or
  rounded outline. A label in a rectangle, and the extent, clip through nested `svg` elements. "The file holds no shape
  ids" is read as no program id, layer name, or label text in any id.
- 2026-12-13 (work-queue, best guess): M4 lets only the scene's live owner export it. Any other program gets
  `not-owned`, as `next-clicks` does. Another program's export would hand it a drawing it did not make.
- 2026-12-13 (work-queue, best guess): M4 keeps the user's Export as SVG on for an empty scene, and it writes the
  background alone, as a program's export of an empty scene it owns does. One action means one thing whoever starts
  it, per ADR-15 (proposed). An earlier version of this entry turned the user's export off for an empty scene. Clear
  Canvas keeps its own rule.
- 2026-12-13 (work-queue, best guess): M4's `export-svg`, `read-result`, and `discard-result` hear a user's clear or a
  revoke once, as every canvas command does.
- 2026-12-13 (work-queue, best guess): M4's `read-result` waits while the file builds, as the map's `read-pins` does.
  The browser answers a read of a running job with `pending` instead. A script hears no events, so a waiting read
  spares it a polling loop.
- 2026-12-13 (work-queue, best guess, addition): M4's canvas schema gained an `export-finished` event, which the
  proposal does not list. The owner's driver hears it as an export's file finishes building, with the handle, the
  size, and whether it failed. ADR-11 says a completion event names the handle of a result kept under one. It extends
  the canvas schema at 0.0.
- 2026-12-13 (work-queue, best guess): M4's handles live in a result store the canvas owns, and its reads are applet
  commands, for drivers and scripts alike. UTERM-054's pane capture reads through exec-wire frames and a store of the
  window's. The capture's route has no form for scripts. The caps and the chunked reads are the same.
- 2026-12-13 (work-queue, best guess): M4 frees a program's export handles when it is revoked, though its scene stays
  live, since ADR-11 says a revocation frees handles. A read it has waiting fails with the revoke's error, which is its
  one notice of the revoke.
- 2026-12-13 (work-queue, best guess): M4's Export as SVG takes the scene when the user chooses it, before the panel
  shows, so the file holds what the user saw then. The panel starts on the desktop, as the screenshot's does, and
  suggests Canvas.svg.
- 2026-12-13 (work-queue): Correction of fact. Dependencies said UTERM-051's off-main restore step is the one "that
  M3's sidecar read uses." The sidecar is M5's, so it now says M5.
- 2026-12-13 (work-queue, best guess): M5 names each sidecar by a UUID the canvas makes, as the terminal's scrollback
  store does. A pane's node ID is per window and can recur in another window or a later launch, so two canvases could
  share a file.
- 2026-12-13 (work-queue, best guess): M5's canvas names no sidecar until its scene first changes in the instance that
  holds the layout lock. It then tells the host at once, so the layout names the file before a crash could leave it
  unnamed. The description became version 2, with the payload `{}` or `{"sidecar": "<UUID>"}`. A canvas that never
  drew writes no file, and a second instance makes no name.
- 2026-12-13 (work-queue, best guess): M5's quit sweep runs only when the final layout save reached the disk. "When
  the sidecar is written and removed" says the sweep runs "at quit after the final layout save." A save that failed
  leaves an older layout file, which may name too few sidecars, and the sweep would delete a live scene. The pending
  writes still finish before the lock goes.
- 2026-12-13 (work-queue, best guess): M5's launch sweep spares every sidecar changed after the launch began. The
  sweep runs once the saver starts, off the main thread. A canvas opened since may have written a file the layout does
  not name yet. Each file's time is read again just before it is removed. The quit sweep has no such guard, since the
  final layout save names every live canvas's file.
- 2026-12-13 (work-queue, best guess): M5 made the layout saver a generic saver, so each sidecar writer keeps the same
  timing: a quiet second, 10 seconds at most, one write at a time, and the newest waiting. Its wait now reports
  whether the newest write worked, which the quit sweep reads.
- 2026-12-13 (work-queue, best guess): M5's sweep reads the older `layout.aside-N.json` copies beside each
  `layout.kept-N.json`, since a copy whose rename failed keeps the older name until a later launch. It also counts a
  window, a node, a description, or a top-level member with a member this build does not know as unreadable, along
  with an unknown node kind. The layout reader keeps each of those as bytes, and a newer build may hold canvas
  descriptions inside them. A canvas description of a newer version, or a version 2 payload of any other form, stops
  the sweep the same way.
- 2026-12-13 (work-queue, best guess): M5's sidecar writes each shape as a program writes it to `add`, and reads it
  back through the canvas schema, the command decoding, and the commit's check. A hand-edited or damaged file then
  meets every refusal a program's commands meet, and fails whole. A fitted shape keeps its size in the file, and is
  refit after the check, so a refit never makes a file this build wrote unreadable.
- 2026-12-13 (work-queue, best guess): M5 counts a newer build's sidecar for a named ID, with none of this build's
  version beside it, as a sidecar this build cannot read, so its pane locks and shows why. Reading it as missing would
  show an empty canvas with a misleading notice.
- 2026-12-13 (work-queue, best guess): M5's canvas never writes a name it made that is already taken on disk when its
  first write runs. It drops the name, so its description never names a file it did not write, and makes another, up
  to four names in all. When all four are taken, it names no file, writes no more, and warns. The pane keeps taking
  drawing, since its scene is in memory. A taken name stays refused for the run, so a closed canvas that undo reopens
  under it makes a new name too. An earlier version of this entry locked the pane on the first taken name. The review
  changed it, since the lock left the description naming the foreign file, and a lock is for a file this build cannot
  read that the description named.
- 2026-12-13 (work-queue, best guess): M5's quit sweep runs on the main thread, so it names its bound, as ADR-08's
  "names the bound that keeps the wait short" asks. It reads at most 64 layout files holding 32 MiB together, and
  looks at most at 4,096 names in the canvas folder. Past either bound it reads nothing and removes nothing.
  Kept-aside copies are never deleted, so without the bound the quit's wait would grow for good. The launch sweep, off
  the main thread, has no bound and does the full work. The quit stops the launch sweep instead of waiting for it.
  Stopping waits at most for one removal under way, and removing less is always safe. An earlier version waited for
  the launch sweep and scanned every layout file at quit, and the review sent it back.
- 2026-12-13 (work-queue, best guess): M5's launch sweep removes the temporary files of the scene file's own form,
  `<UUID>.v<N>.json.tmp-<pid>`, that a crash left. It removes them only at launch, only when older than the launch,
  and never one of this process's own pid, which may be a write in flight. As every sweep, only the instance that holds
  the layout lock runs it.
- 2026-12-13 (work-queue, best guess): M5's sweep keeps an unnamed sidecar of a version newer than this build's, and
  removes only versions this build reads, per ADR-18's rule that data a build cannot read is kept. An earlier version
  removed an unnamed sidecar of any version, and the review sent it back.
- 2026-12-13 (work-queue, best guess): M5's sweep never removes the file of an ID this process holds a writer for, or
  wrote this run. It checks that set just before each removal, under the lock that guards it, so no writer can claim
  the ID in between. That closes the window a clock that moved backward opens past the launch's time guard, and the
  window between reading a file's time and removing it. Quit also writes again each scene whose last write failed,
  not only a scene with a pending change, so a failure that cleared before quit still reaches the disk.
- 2026-12-13 (work-queue, best guess): M5's canvas that undo reopens, in the instance that writes, writes its scene
  back under its name. A restored canvas closed early in a launch can lose its file to the launch sweep, when a layout
  save that drops the pane lands first. Without the write, the next relaunch would report the file missing.
- 2026-12-13 (work-queue, best guess): M6's module is `uniterm/canvas`, imported with the prefix `canvas/`, and exports
  `diagram`, `node`, `connect`, `update-node`, `move-node`, `remove-node`, `disconnect`, `batch`, `graph`, `box`, and
  `revision`. No name clashes with the browser helpers. `layout` is left for M7. A node's `:at` is a rectangle's
  top-left corner and a circle's or ellipse's center, since that is where the canvas places a fitted shape.
- 2026-12-13 (work-queue, best guess): M6's ids are `~n` or `~e` and a number from one counter that is never reset,
  and every id a script passes to the module that starts with `~` must be one the diagram made. The canvas schema is
  unchanged. A reserved character keeps the two kinds of id apart with no change to the wire. A schema rule against
  `~` would also refuse a driver's own ids. The M6 check said "Ids the module makes never collide with ids a script
  writes by hand." It now adds that a hand-written id may not start with `~`. A script that sends such an id with
  `send-command` itself can still collide, and the docs say not to.
- 2026-12-13 (work-queue, best guess): M6 redraws a diagram whole, from a `clear`, on its first call and on the call
  after any failure. A new `diagram` on a pane replaces the older one, which then raises `:superseded`. A REPL that
  evaluates a drawing again makes a new diagram, so it redraws in one revision with fresh ids. The clear also removes
  shapes the script added by hand. Tracking what the scene holds instead would need a read the canvas does not offer,
  and a user's clear or a revoke leaves the module unable to know.
- 2026-12-13 (work-queue, best guess): M6 puts the model back as it was before a call that fails, not only a failed
  batch. A redraw stages the whole model, so a model that kept a refused change would fail the same way on every later
  call.
- 2026-12-13 (work-queue, best guess): M6 lets a connector end at a shape the script added by hand, and refuses it by
  name on a redraw, before anything is sent. The redraw's clear removes that shape, so the canvas would refuse the
  commit on every redraw. Disconnecting the connector lets the next call redraw.
- 2026-12-13 (work-queue, best guess): M6 packs shapes into commands by their exact JSON size, from a size function
  that shares the bridge's writer. No import or binding exposes it to a script. Janet inlines it into the module's
  functions as a constant, so a disassembly can reach it, which grants nothing a script lacks. An earlier version of
  this entry said only the module's scope sees it. An estimate could pass the 32 KiB bound and be refused, or waste
  commands. A diagram whose shapes pass the canvas's 1 MiB staging bound together cannot be redrawn in one commit, and
  its redraws fail with the canvas's error.
- 2026-12-13 (work-queue, best guess): M6 refuses `box` inside a batch of the same diagram, as `:bad-argument`, before
  anything is sent. The batch's changes reach the canvas only when it ends, so a box read inside it would ask about a
  shape the canvas lacks, or answer with a box from before a move. M7's layout reads bounds inside the flush, so this
  does not limit it. A failed `box` marks the diagram for a redraw only on `:refused`, which may be the canvas's notice
  of a user's clear or a revoke, or on `:interrupted`. A read refused for a bad id leaves the canvas as it was, and a
  redraw's clear would remove the shapes added by hand. An earlier version marked the diagram on any failed read, and
  the review sent it back.
- 2026-12-13 (work-queue): The lint resolved a name against the browser module's helpers and called it unknown before
  it tried the canvas module's. Two modules imported under one prefix then reported the second module's helpers as
  unknown. It now tries every bundled module first.
- 2026-12-13 (work-queue, best guess): M7's threshold for "too slow or too large" in "Automatic layout" is over 2
  seconds of wall time in a build that optimizes the C, or over 64 MiB at the VM's peak, judged by the most of five
  runs. Under it the layout ships. Over it the code would still land, with the numbers recorded, and the user would
  decide whether the layout waits. The measurement came in far under, so the user's decision is unchanged.
- 2026-12-13 (work-queue): M7's measurement, five runs of each case in the shim under the default sandbox, against the
  stand-in canvas. The graph has 200 nodes with fitted labels, every seventh a circle and every seventh from the fourth
  an ellipse, and 300 edges between seeded random nodes. Times are min, median, and max in seconds. "Script" is the
  script's own `os/clock` around the call, and "less the stand-in" is the wall time less the time inside the stand-in.
  Peak bytes are the VM's, counted by the allocator wrapper from a reset just before the run, VM start included. Each
  peak was the same in all five runs.

  | Case | Build | Wall | Script | Less the stand-in | Peak bytes |
  | --- | --- | --- | --- | --- | --- |
  | Diagram only | C -O2 | 0.0055, 0.0056, 0.0067 | 0 | 0.0055, 0.0056, 0.0067 | 3,258,496 |
  | Graph, no layout | C -O2 | 0.0251, 0.0254, 0.0263 | 0.0194, 0.0196, 0.0205 | 0.0096, 0.0097, 0.0100 | 4,916,416 |
  | Graph and layout | C -O2 | 0.0998, 0.1001, 0.1010 | 0.0938, 0.0942, 0.0950 | 0.0774, 0.0780, 0.0783 | 6,899,136 |
  | Diagram only | debug, C -O0 | 0.0125, 0.0126, 0.0137 | 0 | 0.0125, 0.0126, 0.0137 | 3,258,496 |
  | Graph, no layout | debug, C -O0 | 0.0583, 0.0589, 0.0613 | 0.0455, 0.0460, 0.0480 | 0.0237, 0.0239, 0.0255 | 4,916,416 |
  | Graph and layout | debug, C -O0 | 0.2925, 0.2932, 0.2954 | 0.2792, 0.2796, 0.2819 | 0.2380, 0.2384, 0.2403 | 6,899,136 |

  The laid-out graph has 2,110 waypoints and stages 110,575 bytes of command arguments, against 43,931 with no layout.
  The optimized build is `make canvas-layout-cost`, Swift at -O and C at -O2, and its witness reported the C
  optimized. The debug build is `make test-package-select` with UNITERM_CANVAS_LAYOUT_COST set, and its witness
  reported the C unoptimized. Janet is 1.43.0.
- 2026-12-13 (work-queue, best guess): M7 measures memory as the peak of the bytes Janet's allocator wrapper counts,
  which already kept the live count exactly. The peak covers every block the VM holds, garbage not yet collected
  included, and nothing else the test process holds. The process's footprint would mix in the test runner and the
  stand-in, so it was not used. The layout's own share is its peak less the same graph's with no layout.
- 2026-12-13 (work-queue, best guess): M7 moved the layout's seam. M6 left an empty place step before staging, but the
  canvas measures only staged shapes, and a fitted node has no size until it is staged. A layout's flush now stages the
  nodes, reads their bounds, lays out, and sends what the placement changed and the connectors, in one commit. Each
  later send is diffed against the shapes the flush already sent, so a node new in the call goes as an add and then
  an update. The bounds read takes 256 ids, since a reply carries at most 63 KiB.
- 2026-12-13 (work-queue, best guess): M7 routes an edge through ports. It leaves below its source's center at the
  edge of the source's rank, passes each rank it skips at its dummy's place, top edge and bottom edge, and enters above
  its target's center at the edge of the target's rank. Points on a straight line are dropped. Its slanted segments
  then sit in the gaps between ranks, where no node is, and the place a dummy holds keeps the node gap from every node.
  An edge between adjacent ranks stays straight unless that line passes through another node's box. Edges joining
  box centers through the dummies alone could cut the corner of a node beside them.
- 2026-12-13 (work-queue, best guess): M7 leaves repeated edges between the same two nodes on one route, drawn over
  each other. Each keeps its own connector, so a click and a label still name it. Spreading them apart would take a
  second route for each.
- 2026-12-13 (work-queue, best guess): M7 refuses a layout whose bend points could pass a bound before it sends
  anything. Ranking needs no sizes, so it runs first. The estimate gives each edge two bend points for each rank it
  spans, at 24 bytes each, on top of the connector with an empty waypoint list, its key included. It counts each node
  twice. Past 1 MiB less 64 KiB it refuses by name, with the bend-point count, as `:bad-argument`. A connector that
  could pass 32 KiB is refused the same way. The canvas counts staged bytes its own way, so its own refusal still
  stands behind this. A second check runs on the placed shapes before they go,
  and catches only coordinates longer than six digits. Refusing after the nodes were staged would leave them staged
  until the next call's redraw.
- 2026-12-13 (work-queue, best guess): M7's layout grows the diagram's extent when the drawing, with its margin, is
  larger. The canvas clips its drawing to the extent, so a layout of more than a few dozen nodes in the default 800
  by 600 would lose part of the drawing. It never shrinks the extent, so a script that declared a larger one keeps
  it, and later redraws keep the grown one. "The shape vocabulary" says the program declares the extent, and here the
  module declares it on the script's behalf. Leaving the extent alone and reporting the drawing's size was the other
  option. A script cannot change a diagram's extent once made, so it would have to draw a new diagram to fit.
- 2026-12-13 (work-queue, best guess): M7's `layout` returns `{:ranks :nodes :bend-points :width :height}`, the last
  two the drawing's size, and nil inside a batch of the same diagram, where the layout runs only when the batch ends.
  Its defaults are a rank gap of 48, a node gap of 32, and a margin of 20. Each gap must be at least 4 and the margin
  at least 0, so rounding to whole units never closes a gap.
- 2026-12-13 (work-queue, best guess): M7 caps each gap and the margin at 10,000, and refuses a larger one by name.
  The canvas refuses a coordinate or an extent past 10,000,000. Without a cap, a huge gap would pass that partway
  through a flush, after the nodes were staged. A cap alone cannot keep every coordinate in bounds, since a long chain
  of ranks adds a gap per rank. So a layout whose gaps and margin alone would pass the bound, for its rank count and
  its widest rank, is refused before anything is sent. Node sizes are known only after the bounds read, so one that
  passes the bound only with them is refused then, before the placement is sent, and the next call redraws.
- 2026-12-13 (work-queue, best guess): M7 keeps the layout's Janet source in a file of its own in the CJanet target,
  run in the canvas module's scope before the module's source. It stays separable from the module, which mattered while
  the measurement could still have held the layout back.
- 2026-12-13 (work-queue, best guess): M7 refuses a layout route that keeps more bend points than a connector takes,
  256, by name as `:bad-argument`, before any connector is sent. The size estimate could not catch it, since 256
  points come to about 6 KiB, far under a command's 32 KiB. A chain of ever wider nodes between two long edges makes
  the right edge turn at every rank, and 200 ranks kept 400 points, which the canvas refused late, after the
  placement went out. The kept points are known only after the bounds read, which needs the nodes staged, so the
  check runs then and the next call redraws. A bound from rank spans alone could run before staging, but it would
  refuse long edges that straighten to a few points and lay out today.
- 2026-12-13 (work-queue, best guess): The canvas module copied five bounds as literals: the command bound, the
  staging bound, the listed bound, the largest coordinate, and now the waypoint bound. The shim now defines each into
  the module's scope from its header, so the module keeps no copy, and a package test holds each header value to its
  source: the shim's command bound and ScriptProtocol's, CanvasLimits' staged bytes, and CanvasSchema's listed,
  coordinate, and waypoint bounds. The module's private bindings die with its scope, so a test cannot read them
  through the module. Exposing them to scripts would add to the scripting API.
- 2026-12-13 (work-queue, override pending): "When the sidecar is written and removed" says a sweep removes sidecars
  "at launch and again at quit after the final layout save." As built, the quit sweep is skipped when the final save
  failed, and it reads and removes nothing past 64 layout files, 32 MiB, or 4,096 names. The run recommends that
  narrowing, since removing less is always safe. The user's text stays as written until the user answers, and the
  recommendation sits beside it as a Pending override.
- 2026-12-14: the user accepted the quit-sweep limits. "When the sidecar is written and removed" now says the quit
  sweep runs only when the final layout save reached the disk, and reads and removes nothing past 64 layout files,
  32 MiB, or 4,096 names. The Pending override line is removed. The user also kept the ADR-05 maintenance hook as a
  deviation, with no amendment.
- 2026-12-13 (work-queue): Correction of fact in the As built notes, after the run's later UI checks passed. M2 said
  "They compile but have not run, since the screen was locked for every UI run so far." M3 said "It was written but
  not run in this milestone, and the UI test target was not compiled here." M4 said "The fixed test, and
  `CommandPaletteUITests`'s new test that runs Export as SVG… from the palette, have not run since." M5 said "It was
  written and not run in this milestone." Each now names the run that passed it. M2 also said "The revoke's failure
  names the revoke and counts as the run's one notice of it." That holds only for an exec driver. A revoked script's
  grant ends, so its waiting read fails as `notFound`, "the program's run ended".

## References

- Original write-up: `~/projects/private_specs/uniterm/spec/research/original-writeup.md`, APPLET-6
