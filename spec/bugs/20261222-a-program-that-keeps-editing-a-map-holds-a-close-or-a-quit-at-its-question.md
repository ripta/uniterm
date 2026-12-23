# A program that keeps editing a map holds a close or a quit at its unsaved question

**Status:** open
**Validation:** confirmed by code trace during the row review of "Make a close, a quit, and a discard wait for a map
save under way". No test ran a program against the question.
**Observed:** 2026-12-22

## Observed

A close or a quit asks about a map tab's unsaved pins. An edit made after the question listed the tab is asked about
again, so no edit is dropped without a word. A program with a grant to edit the map can make such an edit while each
question is up. The user answers Save or Don't Save, and the question comes back. A tab close, a pane close, a window
close, and a quit can then never finish through those two answers. Cancel still works, and it cancels the close. Clear
File Pins and
opening another file ask their discard question again the same way.

ADR-14 P15 says no program may hold any part of the user's attention without limit.

## Cause

`UnsavedSettlement.run` in `Packages/UnitermKit/Sources/AppletKit/UnsavedSettlement.swift` (lines 133 to 163) asks
again about any entry whose edit count moved since the answer. Every document change raises the count, in
`Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift` (line 1418). A program's edit commands go through
it, in `MapViewerApplet+Remote.swift` (lines 79 and 271).

Nothing bounds the rate of program edits. `ProgramBudget` covers the keyboard, the selection, opens, and questions.
`ControlDispatcher` bounds the length of its queue, not its rate.

While the sheet is up, the Revoke, Suspend, and Disconnect menu commands are disabled, in `StandardCommands.swift`
(line 166), and so are the tab menu's items, in `MainWindowController+TabMenu.swift` (line 224). The Controllers &
Permissions window stays reachable at a close, going by the code. Whether it is reachable during a quit was not checked.

The two discard questions loop the same way. Clear File Pins asks again while the edit count differs from the one it
asked about, in `mayClear` (line 909). Opening another file asks again when the count moved, in `loadAside` (line 558,
with the check at line 605). A program's edits are not refused during that load: the edit block reads `opening`, and
this load sets `openingFile`.

Before the save wait landed, Don't Save ended a close or a quit at once, and an edit made while the question was up
was dropped without a word.

## Repro

Not run. A package test could give a window a map with unsaved pins, close it, and have a fake program edit the map
each time the unsaved question shows. Expected: the close finishes after a bounded number of answers. Actual, by the
trace: the question shows again after every Save or Don't Save.

## Fix

One design call: what bounds the program, without dropping an edit of the user's own.

- Refuse a program's edits to a tab while a close, quit, or discard question lists it. The program gets a refusal it
can read,
  and the user's own edits are still asked about. The implementer who traced this recommends it.
- Let Don't Save also cover later program edits to the listed tabs. Those edits are then dropped without a word, and
  the settlement must tell a program's edit from the user's.
- Put Revoke on the sheet, so the user can end the program from the question.
- Limit the rate of program edits. This slows the loop and does not end it.

## Workarounds

Cancel the close, revoke or end the program in the Controllers & Permissions window, then close again.

## Decision record

The proposal that added the questions is implemented and frozen, so it lists no ADR deviation for this. If the
behavior is kept, ADR-14 needs a carve-out, since closing this bug alone would leave the code and the ADR disagreeing.
Refusing a program's edits may clash with ADR-15, which is proposed: "Once a program may act, its action is not
weakened, delayed, or hidden."
