# The canvas names its click event `click` while sibling applets name events in the past tense

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the interfaces uniterm offers to scripts and programs against ADR-17, principle P3. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted. P3 says one thing keeps one name and is
handled the same way throughout those interfaces.

An applet's events tell a driver what happened. The other applets name each one in the past tense. The canvas names
its click event `click`:

| Applet | Event |
|--------|-------|
| Map viewer | `map-clicked`, `pin-selected` |
| Image viewer | `shown` |
| Canvas | `click`, `export-finished` |

The canvas's own second event, `export-finished`, is in the past tense too. An author who knows `map-clicked`
would guess `clicked` for the canvas, and that name matches no event.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- `CanvasApplet/CanvasSchema.swift`, line 310: the event is named `click`. Line 324 names `export-finished`.
- `MapViewerApplet/MapViewerApplet+Remote.swift`, lines 632 and 644: `map-clicked` and `pin-selected`.
- `ImageViewerApplet/ImageViewerApplet+Remote.swift`, line 401: `shown`.

## Repro

Read the `events` list of each schema above.

Expected: every event named in the same tense.

Actual: `click` in the canvas, and the past tense everywhere else.

## Fix

No fix has been chosen. It needs one design call: which form an event name takes. The options are the past tense in
every applet, which renames the canvas's event to a name such as `clicked`, or the bare verb in every applet, which
renames the other four.

The scripting and driver interfaces are external wires at version 0. Under ADR-13, carve-out C1, a rename may land
in place, without a new version.

## Chosen fix

Chosen 2026-12-24: every applet names its events in the past tense. The canvas's `click` event becomes `clicked`.
