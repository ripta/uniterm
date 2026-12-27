# Capture uses different words in Janet and on the driver wire

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the interfaces uniterm offers to scripts and programs against ADR-17, principle P3. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted. P3 says one thing keeps one name and is
handled the same way throughout those interfaces.

A Janet script and an exec driver both capture a pane, read the image in chunks, and free it. The two interfaces
name the parts differently:

| Part | Janet | Driver wire |
|------|-------|-------------|
| The selected tab's content alone | `:of :tab` | `"of":"content"` |
| The whole applet view | `:of :pane` | `"of":"pane"` |
| The whole document of a page | `:of :full-page` | `"of":"full-page"` |
| Read a chunk | `read-capture` | `read-result` |
| Free the handle | `discard-capture` | `discard` |

The two also handle a missing `of` differently. Janet takes `:tab` when the script gives none. The driver wire
refuses a `capture` frame with no `of`.

An author who learned capture in one interface cannot carry the words to the other.

## Cause

Paths are under `Packages/UnitermKit/Sources/`, except those that start with `docs/`.

- `CJanet/uniterm_janet.c`, lines 1979-1986: `capture` reads `:of` as `:tab`, `:pane`, or `:full-page`. Line 1974
  sets `:tab` as the default.
- `ExecDriver/ExecCaptureWire.swift`, lines 4-13: the wire spells the targets `content`, `pane`, and `full-page`.
- `ExecDriver/ExecProtocol.swift`, lines 486-487: a `capture` frame whose `of` is missing, or is none of the three,
  is refused with "its of is not content, pane, or full-page".
- `ScriptWire/ScriptCallTable.swift`, lines 82-83: the Janet functions are `read-capture` and `discard-capture`.
- `ExecDriver/ExecProtocol.swift`, lines 495 and 506: the driver's frames are `read-result` and `discard`.
- `docs/scripting.md`, lines 596, 607, and 612, documents the driver's words. Lines 791-793 list the Janet functions.

## Repro

From an exec driver, send `{"type":"capture","id":1,"pane":"p:...","of":"tab"}`, with the word Janet uses.

Expected: a capture of the selected tab's content.

Actual: the frame is refused with "its of is not content, pane, or full-page".

## Fix

No fix has been chosen. It needs these design calls:

- Which word names the selected tab's content. The options are `tab` in both, or `content` in both.
- Which names read and free a capture. The options are `read-capture` and `discard-capture` in both, or
  `read-result` and `discard` in both. The browser and the canvas also have `read-result` and `discard-result`
  commands of their own, so a third option is `read-result` and `discard-result` in both.
- Whether `of` has a default. The options are a default in both, as Janet has, or a required `of` in both.

The scripting and driver interfaces are external wires at version 0. Under ADR-13, carve-out C1, a rename may land
in place, without a new version.

## Chosen fix

Chosen 2026-12-24: both interfaces use the script's words. The driver side changes.

- The selected tab's content is `tab` in both. The whole applet view stays `pane`, and the whole document stays
  `full-page`.
- Reading a chunk is `read-capture` in both, and freeing the handle is `discard-capture`.
- `of` has a default in both. A capture that names nothing captures the tab.
