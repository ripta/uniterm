# The function table in `docs/scripting.md` leaves out registered functions

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the interfaces uniterm offers to scripts and programs against ADR-17, principle P3. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted. P3 says one thing keeps one name and is
handled the same way throughout those interfaces.

`docs/scripting.md` has a table named "The Functions", on lines 770-803. The page's opening says the Janet functions
a program calls are there. The table leaves out twelve functions the `uniterm` module registers:

- `post-status`
- `read-clipboard` and `write-clipboard`
- `wait-form` and `discard-form`
- `ask`, `ask-confirm`, `ask-text`, `ask-choose`, `ask-number`, `ask-color`, and `ask-file`

A search of every file under `docs/` finds this much of them:

- `post-status` appears once, in `docs/scripting.md`, line 76, as an example of a call that names no target. The same
  line says "the clipboard calls" and names neither.
- `docs/scripting.md`, line 701, says "the `ask-*` functions" in the row of a table of turn budgets.
- `read-clipboard`, `write-clipboard`, `wait-form`, `discard-form`, and each of the seven `ask` names appear
  nowhere under `docs/`. Line 701 covers six of the seven by its pattern, and the plain `ask` function not at all.

No doc says what any of the twelve takes or answers. An author finds them only by reading the source.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- `ScriptWire/ScriptCallTable.swift`, lines 58, 75-76, and 78-79: `post-status`, `read-clipboard`,
  `write-clipboard`, `wait-form`, and `discard-form` are among the names of the module's functions.
- `ScriptWire/ScriptCallTable.swift`, lines 193-199: the seven `ask` helpers are registered with the power each
  needs.
- `docs/scripting.md`, lines 770-803: the table has no row for any of them. Every other name on lines 58-84 of the
  call table has a row.

## Repro

Compare the names in `ScriptCallTable.swift` with the first column of the table.

Expected: a row for each function a script can call.

Actual: twelve functions have no row.

## Fix

Add a row for each of the twelve functions, with what it takes and what it answers. It needs no design call.

The scripting and driver interfaces are external wires at version 0. Under ADR-13, carve-out C1, a rename may land
in place, without a new version.
