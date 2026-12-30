# A handle is a number in the text and image viewers and a string in the other applets

**Status:** fixed 2026-12-30
**Fixed:** 2026-12-30
**Estimate:** medium; no open design decisions. `docs/interface-guidelines.md` line 115 says a handle is a string, and
the fix recorded on 2026-12-24 makes it one in the two viewers. It changes a script-facing value at version 0, in
place, so the user confirms it.
**Observed:** 2026-12-24

## Observed

Found by a survey of the interfaces uniterm offers to scripts and programs against ADR-17, principle P3. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted. P3 says one thing keeps one name and is
handled the same way throughout those interfaces.

An applet command that starts work answers with a handle. A later command names the work by that handle. The text
viewer and the image viewer take the handle as a whole number, such as `1`. The browser, the canvas, and the map
viewer take it as a string, such as `"h1"`.

A helper that keeps or passes on any applet's handle has to treat the two types apart. A string sent to a viewer's
`wait` fails the schema check, and so does a number sent to the browser's `wait-save` or `read-result`.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- `TextViewerApplet/TextViewerRemote.swift`, line 232: `wait` takes `handle` as an integer from 1.
- `ImageViewerApplet/ImageViewerApplet+Remote.swift`, line 393: `wait` takes `handle` as an integer from 1.
- `BrowserApplet/BrowserApplet+Remote.swift`, lines 660 and 673: `read-result` and `discard-result` take `handle`
  as a string of at most 32 bytes. Lines 1129-1131 give `wait-save` and `discard-save` the same string handle.
- `CanvasApplet/CanvasSchema.swift`, lines 297 and 305: `read-result` and `discard-result` take a string handle. The
  `export-finished` event on line 329 carries one.
- `MapViewerApplet/MapViewerApplet+Remote.swift`, line 608: `read-pins` takes a string handle.

## Repro

Read the `handle` argument of each command above in its schema.

Expected: one type for a handle in every applet.

Actual: an integer in two applets and a string in three.

## Fix

No fix has been chosen. It needs one design call: which type a handle has. The options are a string in every applet,
or a whole number in every applet.

The scripting and driver interfaces are external wires at version 0. Under ADR-13, carve-out C1, a rename may land
in place, without a new version.

## Chosen fix

Chosen 2026-12-24: a handle is a string in every applet. The text viewer and the image viewer change.

## Triage 2026-12-29

Still a bug. A temporary package test in the VM, since removed, showed that the text viewer's `show-markdown` and the
image viewer's `show` answer `{"handle": 1}`, a number. Their `wait` refuses a string handle with `bad-argument`,
"the arguments.handle must be a whole number". The string handles of the browser, canvas, and map viewer were traced
in their schemas, not run. The line numbers under Cause have moved: the text viewer's schema is at line 250, the image
viewer's at line 406, and the map viewer's `read-pins` at line 615.

### Is it a bug?

Yes. `docs/interface-guidelines.md` line 115 says "A handle is a string." Line 120 says that applets which wait on a
handle take the same arguments and answer the same way. ADR-17 P3 asks the same of every script interface.

The case for harmless is that a script which passes a handle back unchanged works with either type, and no script or
test in the repo fails today. That limits the harm, and the report's helper that "keeps or passes on" a handle is
overstated for passing on. It does not remove the break. An author of a controller or an exec driver who stores a
handle, builds one, or writes typed code from the schemas meets two types, and the written standard names one.

### Fix estimate

Both viewers keep whole numbers inside and convert at the command boundary: the reply, the `wait` schema, and the
`wait` decoding. The string is `h<serial>`, as `ResultStore` makes it in `AppletKit/ResultStore.swift` line 200. A
string that names no handle is `not-found`, as an unknown number is now. A number is refused by the schema and never
reinterpreted, as ADR-13 C1 asks. The command schema versions stay 0, and the change lands in place.

Files:

- `TextViewerApplet/TextViewerRemote.swift` and `TextViewerApplet/TextViewerApplet+Remote.swift`
- `ImageViewerApplet/ImageViewerApplet+Remote.swift`
- the tests that build or read a viewer's handle as a number, and the fake replies in `PresenterExampleTests`

## Fix on 2026-12-30

The user confirmed the change. A handle is now a string in the text viewer and the image viewer.

- `AppletKit/HandleText.swift`, new: writes a count as `h<serial>`, and reads it back only from that exact text.
- `TextViewerApplet/TextViewerRemote.swift` and `TextViewerApplet+Remote.swift`: the reply, the `wait` schema, and
  the `wait` decoding use the string. The "Wait on handle" message names it.
- `ImageViewerApplet/ImageViewerApplet+Remote.swift`: the same.
- Tests: a new test in `TextViewerRemoteTests` and one in `ImageViewerControlTests` failed first. The tests that built
  a number handle now build the string, in those two files, `TextViewerTabsTests`, `ImageRelistTests`,
  `PresenterExampleTests`, and `WindowKitTests/TextViewerRemoteWindowTests`.

Both viewers answer `"h1"` where they answered `1`. A number sent to `wait` is refused with `bad-argument`. A string
that names no handle, another spelling such as `h01` included, is `not-found`. The schema versions stay 0.

A question form's handle is still a number. That is its own bug,
`20261228-a-question-forms-handle-is-a-number.md`.
