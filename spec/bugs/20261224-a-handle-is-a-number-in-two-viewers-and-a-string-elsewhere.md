# A handle is a number in the text and image viewers and a string in the other applets

**Status:** open
**Validation:** traced in the code, not run in the app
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
