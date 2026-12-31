# Capture uses different words in Janet and on the driver wire

**Status:** open
**Estimate:** large, since it renames message types and a value in the driver wire, a published interface. Three
design calls are named: the word for the selected tab's content, the names that read and free a capture, and whether
`of` has a default. "Chosen fix" records a choice for each, dated 2026-12-24. It cites no answer from the user, no ADR,
and no Decision Log, so who made it is not confirmed. A second reading on 2026-12-30 added two calls: whether `capture`
may gain a default for `of` under its present name, and how the value `content` is retired. See "Critique 2026-12-30".
**Purpose:** a script and a driver use the same words for the same thing, so whoever learns capture in one can use it in
the other. `docs/interface-guidelines.md` lines 112 and 117, and `spec/adr/ADR-17-interface-consistency.md` lines
38-41 (P3, accepted).
**Reach:** anyone who writes an exec driver that captures a pane, using the words Janet uses. The frames are in the
shipped wire, `ExecDriver/ExecProtocol.swift` lines 475-509, and documented at `docs/scripting.md` lines 709-737.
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

- `CJanet/uniterm_janet.c`, lines 1976-1990: `capture` reads `:of` as `:tab`, `:pane`, or `:full-page`. Line 1974
  sets `:tab` as the default.
- `ExecDriver/ExecCaptureWire.swift`, lines 4-13: the wire spells the targets `content`, `pane`, and `full-page`.
- `ExecDriver/ExecProtocol.swift`, lines 486-487: a `capture` frame whose `of` is missing, or is none of the three,
  is refused with "its of is not content, pane, or full-page".
- `ScriptWire/ScriptCallTable.swift`, lines 82-83: the Janet functions are `read-capture` and `discard-capture`.
- `ExecDriver/ExecProtocol.swift`, lines 495 and 506: the driver's frames are `read-result` and `discard`.
- `docs/scripting.md`, lines 704, 717, and 722, documents the driver's words. Lines 901-903 list the Janet functions.

## Repro

From an exec driver, send `{"type":"capture","id":1,"pane":"p:...","of":"tab"}`, with the word Janet uses.

Expected: a capture of the selected tab's content.

Actual: the frame is refused with "its of is not content, pane, or full-page".

## Is it a bug?

Yes. `docs/interface-guidelines.md`, line 112, says a driver's message is not a second vocabulary. Line 117 says a
capture names what it captures as `tab`, `pane`, or `full-page`, and that one that names nothing captures the tab.
ADR-17 P3 says one thing keeps one name in these interfaces. The driver wire breaks all of these. Driver authors hit it
in the shipped app. The refusal is loud and `docs/scripting.md` documents the driver's words as they are, so nothing
is lost.

The case for intent is that UTERM-055 "The frames' fields" settled these words for the exec frames, in the style of the
other exec command frames, and that `content` says it leaves out the applet's chrome. It does not hold. That rationale
is about field sets and never argues for a second word. The guideline is later and states the opposite.

Checked on 2026-12-29 with a temporary package test in the VM, since removed:

- Ran: a `capture` frame with `"of":"tab"` is refused with "its of is not content, pane, or full-page".
- Ran: a `capture` frame with no `of` is refused the same way.
- Ran: the message types `read-capture` and `discard-capture` are refused as unknown.
- Ran: the existing `ExecCaptureFramesTests` and `ScriptCaptureJanetTests` pass.
- Traced only: that a refused frame ends the driver, and the script side's default.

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

This choice is recorded without citing an answer from the user, so who made it is not confirmed. The commit that
recorded it is "Record the chosen fixes for the interface bugs". The Decision Log of
`spec/proposals/UTERM-054-screenshot-a-pane-or-tab.md`, lines 1366-1369, holds an earlier autonomous entry that says
the exec frames keep their own names. It predates the guideline lines above.

- The selected tab's content is `tab` in both. The whole applet view stays `pane`, and the whole document stays
  `full-page`.
- Reading a chunk is `read-capture` in both, and freeing the handle is `discard-capture`.
- `of` has a default in both. A capture that names nothing captures the tab.

For the fix:

- `read-result` and `discard` join `ExecRetired` in `ExecDriver/ExecProtocol.swift` as retired message types. That
  list's comment states the rule: the changed thing takes a new name, and its old name is added there.
- `"of":"content"` is a value, which that list does not hold. The refusal already names the values that work.
- The read hold matches the name `read-result`, at `ExecDriver/ExecDriverChannel.swift` line 596 and
  `ExecProtocol.heldCommands`. A renamed frame must still be held. The browser's `read-result` command keeps its name
  and its hold.
- With a default, a `capture` frame that names a pane and neither `of` nor `tab` is a tab capture with no tab. It is
  answered with `bad-argument`, as such a frame with `of` is today.

[20261224-some-messages-say-pane-and-window-where-the-rest-say-pane-id](20261224-some-messages-say-pane-and-window-where-the-rest-say-pane-id.md)
renames `pane` and `tab` in the same `capture` frame.

## Critique 2026-12-30

A second reading upheld the report and found two design calls the fix forces that this file did not name.

- **A default under the same message name.** `spec/proposals/UTERM-063-outside-wires-stay-at-version-0.md`, lines
  163-165, says that changing what an omission does takes a new name, unless the omission is now refused. The comment
  on `ExecProtocol` in `ExecDriver/ExecProtocol.swift`, lines 19-22, says the same. Today a `capture` frame with no
  `of` is refused. The recorded choice gives that omission a meaning under the same type. The options are to call a
  refusal that becomes a meaning no change of meaning, to rename the frame, or to keep `of` required on the exec wire.
- **How `content` is retired.** The same rule retires an enumerated value by name, with a test that sends each retired
  name. `ExecRetiredName`, at lines 92-100 of that file, holds a message type and a key, and no value. Either the
  table learns to hold a value, or the refusal that lists the valid values stands in for it.

The strongest case that the wording is by design is "The frames' fields" in UTERM-055, lines 191-219, which turned down
mirroring ScriptWire. The Decision Log of UTERM-054, lines 1367-1369, keeps the exec names too, and
`ExecCaptureFramesTests.swift`, lines 76-77, asserts that `"of":"tab"` and a missing `of` are refused. Both entries are
marked autonomous, and both predate ADR-17's P3 and the guideline lines, which are dated 2026-12-24. So they do not
settle it.

For the fix:

- `WindowKit/MainWindowController+DriverCapture.swift`, lines 113-120, holds an error that says "content or full-page
  capture". `ExecDriverCaptureTests.swift` changes with it.
- `heldCommands` keeps `read-result` for the browser and the canvas, and gains `read-capture`. Without that,
  `holdIfRead` in `ExecDriverChannel.swift`, line 785, runs a capture read unheld.
- The bug linked above renames keys in the same frame. Whether the two land together is open.
