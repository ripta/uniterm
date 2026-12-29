# The canvas names its click event `click` while sibling applets name events in the past tense

**Status:** open
**Estimate:** large, since it renames a published script interface; the rename is a few lines in one applet. Open:
the go-ahead for the rename, and whether the browser's page events that are not in the past tense change too.
**Observed:** 2026-12-24

## Observed

Found by a survey of the interfaces uniterm offers to scripts and programs against ADR-17, principle P3. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted. P3 says one thing keeps one name and is
handled the same way throughout those interfaces.

An applet's events tell a driver what happened. The other applets that declare events in their schema name each one in
the past tense. The browser's page events do not all do so. See "Is it a bug?". The canvas names its click event
`click`:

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
- `MapViewerApplet/MapViewerApplet+Remote.swift`, lines 639 and 651: `map-clicked` and `pin-selected`.
- `ImageViewerApplet/ImageViewerApplet+Remote.swift`, line 414: `shown`.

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

## Is it a bug?

Checked 2026-12-29.

Yes. `docs/interface-guidelines.md` line 116 says an event is named in the past tense, and gives `clicked` as an
example. ADR-17 P3 says an interface a program uses names one kind of thing the same way throughout.

Who hits it: an author of an exec driver that owns a canvas scene. The driver receives the event as `click`. A driver
written to match `clicked` receives nothing it recognizes, with no error. A script is not affected, since it reads
clicks with `next-clicks`.

The case that it is harmless: the schema declares `click`, two tests and the `driver.pl` fixture use it, and UTERM-010
records it as built. An author who reads the schema gets the right name. The harm is only to one who guesses. That
case does not hold. UTERM-010 records what was built and gives no reason for the name. The guideline is later and names
the standard. The harm is small.

Ran on 2026-12-29 in the VM: `CanvasClickTests/testAClickReachesTheOwnersDriverAsAnEventWithItsPositionRevisionAndShape`
and `CanvasClickTests/testTheClickEventIsDeclaredAndItsExampleFitsIt`, 2 tests, 0 failures. They assert that the
driver's sink receives `click`. The app build succeeded. The rest was traced, not run.

The claim that every other applet uses the past tense is wrong for the browser. `BrowserApplet/BrowserEvents.swift`
names these page events, which a script reads with `next-events`: `server-redirect`, `console-message`,
`uncaught-exception`, `console-watch`, `network-control`, `debugger`, `network-request`, `network-response`, and
`network-watch`.

## Open decisions

1. Rename the canvas's `click` to `clicked`. This is the recorded choice and the guideline's own example. It changes a
   published script interface. It lands in place at version 0, with no alias. An older driver that matches `click` stops
   acting on clicks without an error.
2. Whether this fix also renames the browser's page events listed above. The chosen fix says every applet, which reads
   as including them. They need a name each, and some report a state and not one happening, such as `console-watch`.

## Fix outline

- Change `CanvasApplet/CanvasSchema.swift` line 310 and `CanvasApplet/CanvasApplet.swift` lines 430 and 444.
- Change `Tests/ExecTestSupport/Fixtures/driver.pl` line 229, `Tests/CanvasAppletTests/CanvasClickTests.swift`, and
  line 219 of `Tests/WindowKitTests/CanvasWindowTests.swift`.
- Regression test: change `CanvasClickTests` to expect `clicked` first, and see it fail.
- Test classes: `CanvasClickTests` and `CanvasWindowTests`. No UI test was found that reads the event name.
