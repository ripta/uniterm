# Some messages name a place `pane` and `window` where the rest say `pane-id` and `window-id`

**Status:** open
**Estimate:** large, since it renames keys in the script interface and the driver wire. Open design calls: which name
wins, what happens to the losing name, and whether the four places change together. A second reading on 2026-12-30
added one: whether a message uniterm sends carries only the long key, or both for a time. See "Critique 2026-12-30".
**Purpose:** one thing keeps one name in the interfaces scripts and drivers use, per `spec/adr/ADR-17-interface-consistency.md`
P3, lines 38-41, and `docs/interface-guidelines.md`, lines 113-114.
**Reach:** authors of Janet scripts that read a command event or call `open-file`, and authors of exec drivers that read an
`invocation` or send a `capture`, in normal use of those documented calls (`docs/scripting.md`, lines 306, 649, 720, and
1061).
**Observed:** 2026-12-24

## Observed

Found by a survey of the interfaces uniterm offers to scripts and programs against ADR-17, principle P3. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted. P3 says one thing keeps one name and is
handled the same way throughout those interfaces.

A reply names a place by `window-id`, `pane-id`, and `tab-id`. `docs/scripting.md`, lines 55-56, says the keys
`:window`, `:pane`, and `:tab` are retired, and that no reply carries them. Four other messages still use the short
names for the same identities:

- A command event that a Janet script reads carries `:pane` and `:window`.
- The driver's `invocation` frame carries `pane`. The `hello` frame on the same wire carries `pane-id`.
- The driver's `capture` frame takes `pane` and `tab`. The `command` frame on the same wire takes `pane-id` and
  `tab-id`, and refuses `pane` as retired.
- Janet's `open-file` takes `:pane`. A layout takes `:pane-id` and refuses `:pane`.

An author who reads `:pane-id` from a command event gets nil. A driver that reuses its command keys in a capture is
refused, and a wire error closes the channel. A script that passes `:pane-id` to `open-file` is refused too.

## Cause

Paths are under `Packages/UnitermKit/Sources/`, except those that start with `docs/`.

- `ScriptHost/ScriptCommands.swift`, lines 368-370: the reply of a read puts each event's pane under `pane` and its
  window under `window`.
- `CJanet/uniterm_janet.c`, line 2847: `fetch-commands` builds each event with `:pane` and `:window`. The
  `next-command` docstring on line 2861 shows the event as `{:name :next-slide :pane id :window window-id ...}`.
- `ExecDriver/ExecProtocol.swift`, line 305: the `hello` frame sends `pane-id`.
- `ExecDriver/ExecProtocol.swift`, lines 333-334: the `invocation` frame sends `pane`. `docs/scripting.md`, line 635,
  shows the frame that way.
- `ExecDriver/ExecProtocol.swift`, lines 401-403: the `command` frame knows `pane-id` and `tab-id`. Lines 105-109
  retire `pane` in a `command`, since it once named the pane by number.
- `ExecDriver/ExecProtocol.swift`, lines 476-493: the `capture` frame knows `id`, `pane`, `of`, and `tab`. Its
  refusal on lines 482-483 says to name the pane with `pane`, "the identity the app's hello and a find carry". The
  hello carries that identity as `pane-id`.
- `CJanet/uniterm_janet.c`, line 1318: `open-file` answers "the only option is :pane" to any other option.
  `docs/scripting.md`, lines 65 and 313, list the option as `:pane`.
- `WindowKit/LayoutRequest.swift`, lines 131-135: a layout that holds `pane` or `window` is refused as retired. The
  comment at `CJanet/uniterm_janet.c`, line 1683, and `docs/scripting.md`, line 285, name the key as `:pane-id`.

## Repro

In a Janet script that declared a command, read `(get event :pane-id)` from the event `next-command` returns.

Expected: the pane's identity, under the key every reply uses.

Actual: nil. The identity is under `:pane`.

From an exec driver, send `{"type":"capture","id":1,"pane-id":"p:...","of":"pane"}`.

Expected: the capture runs, since `pane-id` is the key a `command` frame takes.

Actual: the frame is refused with `the key "pane-id" in a "capture" message, which this uniterm does not know`.

## Is it a bug?

Yes. `docs/interface-guidelines.md`, lines 113-114, says a place is named `window-id`, `pane-id`, or `tab-id` in every
message, in both directions, and that `window`, `pane`, and `tab` are retired as keys for a place. ADR-17 P3 says one
thing keeps one name in these interfaces. Script and driver authors hit it in the shipped app.

The case for intent is that `docs/scripting.md` documents each short name as it is (lines 65, 254, 635, 704, 1049), and
that lines 55-56 retire the short keys only for replies. It does not hold. Those lines describe the code, and the
guideline covers every message in both directions.

Checked on 2026-12-29 with temporary package tests in the VM, since removed:

- Ran: `(event :pane-id)` is nil and `(event :pane)` holds the identity, against a fake host.
- Ran: `open-file` with `:pane-id` raises "the only option is :pane".
- Ran: the decoder refuses `pane-id` and `tab-id` in a `capture` frame as unknown keys.
- Ran: the existing test that pins `pane` in the `invocation` frame passes.
- Traced only: the `hello`, `command`, and layout sides, and that a refused frame ends the driver.

## Fix

No fix has been chosen. It needs these design calls:

- Which name wins. The options are `pane-id`, `window-id`, and `tab-id` everywhere, as replies use, or the short
  names everywhere. The second option reverses the retirement that `docs/scripting.md` records.
- What happens to the losing name in each message. The options are to refuse it by name as retired, as the
  `command` frame and a layout do today, or to refuse it as unknown.
- Whether the four places change together or one at a time.

The scripting and driver interfaces are external wires at version 0. Under ADR-13, carve-out C1, a rename may land
in place, without a new version.

## Chosen fix

Chosen 2026-12-24: every message uses `pane-id`, `window-id`, and `tab-id`. This is the first call's first option, the
names replies use.

Command events, the driver's `invocation` and `capture` frames, and `open-file` change to match.

The other two design calls are not settled here: what happens to the short name in each message, and whether the places
change together.

Recommended for those two on 2026-12-29, not yet confirmed:

- Refuse a short name a caller sends as retired, by name: `pane` and `tab` in a `capture` frame, and `:pane` in
  `open-file`. `ExecRetired` in `ExecDriver/ExecProtocol.swift` states this rule for the exec wire, and a layout does
  the same. A message uniterm sends carries only the long key, so a script that reads `:pane` from an event gets nil.
- Change the four places together.

[20261224-capture-uses-different-words-in-janet-and-on-the-driver-wire](20261224-capture-uses-different-words-in-janet-and-on-the-driver-wire.md)
changes the same `capture` frame.

## Triage 2026-12-30

Traced against the current code. All four places still use the short names. Nothing was built or run.

The "Chosen fix" above is recorded and cites no answer from the user. Who made it is not confirmed.

Earlier proposal entries record the short names. None of them is credited to the user. A fix that renames would amend
them.

- Command events: `spec/proposals/UTERM-026-screen-control.md`, lines 347-348, under an autonomous decision, keeps
  `:pane` and adds `:window`, so that scripts that read `:pane` keep working.
- `invocation`: `spec/proposals/UTERM-028-exec-driver-commands.md`, lines 236-237, under an autonomous decision, sends
  `pane`.
- `capture`: `spec/proposals/UTERM-055-exec-drivers-capture-panes.md`, line 199 (autonomous) and lines 503-504 (run
  best guess), say the key stays `pane`.
- `open-file`: `spec/proposals/UTERM-018-open-in-nearest-capable-pane.md`, lines 738-739, records `:pane` in an As
  built note, which is not a decision.
- The losing name: `spec/proposals/UTERM-064-programs-name-what-they-act-on.md`, lines 236-240 (autonomous), refuses
  the old numeric `pane` and `window` keys by name in JSON bodies. It does not speak to these four places.
- Whether the four change together: no entry found.

Tests that assert the present names, under `Packages/UnitermKit/Tests/`:

- `ScriptHostTests/ScriptCommandEventTests.swift`, line 259, and `ScriptHostTests/DeclaredFileRunTests.swift`, line 918.
- `ExecDriverTests/ExecCommandFramesTests.swift`, line 199.
- `ExecDriverTests/ExecCaptureFramesTests.swift`, lines 35-41.
- `ScriptHostTests/Fixtures/open-file.janet` and `bad-open-file.janet`.

The `docs/scripting.md` line numbers above have since moved. Lines 254, 285, 635, 704, and 1049 are now 264, 295, 649,
720, and 1061.

## Critique 2026-12-30

A second reading upheld the report. It corrects two lines of the triage above, and adds a decision.

The triage says UTERM-064 does not speak to these four places. It does, for one of them. Lines 238-240 of
`spec/proposals/UTERM-064-programs-name-what-they-act-on.md` name the exec capture frames: an identity there goes under
a new key, and the numeric `pane` key is refused by name. UTERM-055, lines 503-504, later kept `pane`, as a run best
guess. So for `capture`, what happens to the losing name is largely recorded, as an autonomous entry.

The triage leaves out `spec/proposals/UTERM-063-outside-wires-stay-at-version-0.md`, lines 163-170, also autonomous.
Each wire keeps a table of retired names, and a test sends each one. That supports `pane` and `tab` of `capture` going
into `ExecRetired`. It does not cover `open-file`, whose option the Janet shim checks.

The added decision is about the messages uniterm sends. After the rename, a script that reads `(event :pane)` gets nil,
and a driver that reads `pane` from an `invocation` gets nothing. No refusal can catch either, since uniterm is the
sender. The options are a clean switch, or sending both keys for a time. The recommendation of 2026-12-29 above assumes
the clean switch without asking. Sending both keeps a retired key in use.

`docs/scripting.md`, lines 55-56, retires the short keys for replies only. Lines 65, 649, 716, and 1061 document the
short names.

More places a fix touches:

- `uniterm_janet.c`, line 2695: the docstring of `read-command-events` shows `:pane` and leaves out `:window`. The
  docstring of `open-file` is at lines 2562-2566.
- `docs/scripting.md`, lines 65, 306, 323-331, and 908.
- `ScriptRuntimeTests/ScriptCommandsJanetTests.swift`, lines 132 and 286. Line 286 asserts `(nil? (chosen :pane))`. It
  would pass after the rename and prove nothing.
- `WindowKitTests/ExecDriverCaptureTests.swift`, lines 106 and 443-602.
- `WindowKitTests/ExecDriverTrustTests.swift`, lines 690 and 719.
- `ExecTestSupport/Fixtures/driver.pl`, lines 491 and 495.
- `UITests/ScriptRunUITests.swift`, line 187.

Not checked: whether `driver.pl` reads the invocation's `pane`.
