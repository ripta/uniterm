# A program that keeps editing a map holds a close or a quit at its unsaved question

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Estimate:** medium; one design decision, settled by the user on 2026-12-29: a program's edits are refused meanwhile
**Observed:** 2026-12-22

## Observed

A close or a quit asks about a map tab's unsaved pins. An edit made after the question listed the tab is asked about
again, so no edit is dropped without a word. A program with a grant to edit the map can make such an edit while each
question is up. After Don't Save the question then comes back every time. Save writes an edit made while the question
was up, so it brings the question back only when an edit lands while the write runs. A tab close, a pane close, a
window close, and a quit can then be held for as long as the program keeps editing. Cancel still works, and it cancels
the close. Clear File Pins and opening another file ask their discard question again the same way.

ADR-14 P15 says no program may hold any part of the user's attention without limit.

## Cause

`UnsavedSettlement.run` in `Packages/UnitermKit/Sources/AppletKit/UnsavedSettlement.swift` (line 133) asks again about
any entry whose edit count moved since the answer. Every document change that registers an undo step raises the count,
in `Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift` (line 1798). A program's edit commands go
through it, from `MapViewerApplet+Remote.swift`.

Nothing bounds the rate of program edits. `ProgramBudget` covers the keyboard, the selection, opens, and questions.
`ControlDispatcher` bounds the length of its queue, not its rate.

Disconnect Pane, Revoke All Controllers, and Suspend Controller are not gated on a sheet, going by the code. They are
built by the `control` helper in `Commands/StandardCommands.swift`, whose comment says they stay available while a
sheet shows. The tab menu's items are disabled while a sheet is up. Whether the menu bar commands work during the sheet
of a close or a quit was not run.

The two discard questions loop the same way. Clear File Pins asks again while the edit count differs from the one it
asked about, in `mayDiscard` (line 1240). Opening another file asks again when the count moved, in `loadAside` (line
702, with the check at line 754). A program's edits are not refused during that load: the edit block reads `opening`,
and this load sets `openingFile`.

Before the save wait landed, Don't Save ended a close or a quit at once, and an edit made while the question was up
was dropped without a word.

## Repro

Run on 2026-12-28 with a temporary package test, then removed. A map pane had a tab with one unsaved pin, and each
question submitted an `add-pin` command through a `ControlDispatcher`, for the first 25 questions only. Every edit was
accepted.

- Tab close, Don't Save: 26 questions. The close finished only once the program stopped.
- Tab close, Save, with the edit made while the question was up: 1 question, and the close finished.
- Tab close, Save, with the edit made while the write ran: 26 questions.
- Clear File Pins, Discard: 26 questions.
- Opening another file, Discard: 26 questions.

A window close and a quit were not run. They use the same `UnsavedSettlement.run` loop.

## Fix

One design call: what bounds the program, without dropping an edit of the user's own.

- Refuse a program's edits to a tab while a close, quit, or discard question lists it. The program gets a refusal it
  can read, and the user's own edits are still asked about. The implementer who traced this recommends it. It delays an
  action the program is allowed to take, against ADR-15 P2, so ADR-15 would need a carve-out.
- Let Don't Save also cover later program edits to the listed tabs. Those edits are then dropped without a question,
  and the settlement must tell a program's edit from the user's. A closed tab keeps its pins for Reopen. A closed window
  and a quit do not.
- Put Revoke on the sheet, so the user can end the program from the question. It changes no edit rule, but the loop
  lasts until the user picks it.
- Limit the rate of program edits. This slows the loop and does not end it.

## Workarounds

Cancel the close, revoke or end the program, then close again. Revoke All Controllers may also work from the menu while
the question is up, going by the code.

## Decision record

The proposal that added the questions is implemented and frozen, so it lists no ADR deviation for this. If the
behavior is kept, ADR-14 needs a carve-out, since closing this bug alone would leave the code and the ADR disagreeing.
ADR-15 is accepted. Its P2 says of a program that may act: "its action is not weakened, delayed, or hidden." Refusing
edits during a question conflicts with it unless a carve-out is added.

## Fix, 2026-12-29

The user chose, on 2026-12-29, to refuse a program's edits while the user is asked, and approved a carve-out for it,
ADR-15 C3.

- A close or a quit tells every applet it covers that it is settling, from its first question until it ends. A map then
  refuses `add-pin`, `remove-pin`, `clear-pins`, and `set-pins` from a program, in every tab of the pane, with "the
  map is settling its unsaved pins with the user. Try again once that ends". The saves a Save answer starts are covered
  too.
- A close of some tabs covers those tabs only.
- Clear File Pins, Try Again, and opening another file refuse the same commands while their discard question is up.
- The user's own edits are not refused, and are asked about again, as before.
- The hold covers a clean tab and a tab opened meanwhile, not only the tabs a question listed. A first version held
  the listed tabs alone, and a program's edit to a clean tab still brought the question back.

Two things stay as they were. A window close or a quit asks its question about running programs between two
settlements, and an edit a program makes while that question is up brings one more unsaved question. A program that
opens a new pane during a window close or a quit, and edits there, is filed as
[20261229-a-pane-a-program-opens-during-a-close-brings-the-unsaved-question-back](20261229-a-pane-a-program-opens-during-a-close-brings-the-unsaved-question-back.md).

Files: `AppletKit/Applet.swift` (`setSettlingUnsavedWork`), `AppletKit/UnsavedSettlement.swift`,
`MapViewerApplet.swift`, `MapViewerApplet+Remote.swift`, `MapViewerApplet+Tabs.swift`, `MapViewerPane.swift`, and
`spec/adr/ADR-15-program-actions.md`. Tests: `MapEditCommandTests` and `UnsavedSettlementTests`.
`testAProgramsEditWhileACloseAsksIsRefusedAndTheQuestionComesOnce` failed before the fix with 26 questions.
