# The function table in `docs/scripting.md` leaves out registered functions

**Status:** open
**Estimate:** small; one open design decision, whether the browser and canvas helpers need rows too. See "Critique on
2026-12-29".
**Observed:** 2026-12-24
**Purpose:** the table is where an author finds each function uniterm offers to a script, with what it takes and answers,
per `docs/interface-guidelines.md` line 122 and lines 105-107.
**Reach:** an author of a Janet program who reads `docs/scripting.md`, the reference for authors, and looks for a
function such as `read-clipboard` or `ask-confirm` in "The Functions" finds no row.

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

## Triage, 2026-12-29

Still a bug. A temporary package test compared `ScriptLint.moduleFunctions()` with the first column of the table, in
the VM. The module has 45 functions and the table has 32 rows. No row names a function that does not exist.

Thirteen functions have no row, not twelve. The list above misses `api-version`.

Some line numbers above are stale. The table is now on lines 878-913 of `docs/scripting.md`. The `ask-*` mention is on
line 821.

### Is it a bug?

Yes. `docs/interface-guidelines.md`, line 122, says "Every function uniterm offers has a row in the function table of
`docs/scripting.md`." ADR-17 P3, cited above, is about names and handling. It does not ask for a row.

An author who reads the docs cannot learn that `read-clipboard` or `write-clipboard` exists. The docstrings in
`uniterm_janet.c` do describe all thirteen, and `(doc uniterm/ask)` should show them. That was traced, not run. So
"only by reading the source" above overstates the harm. It does not make the table right.

### Fix

- Add thirteen rows to the table in `docs/scripting.md`, one per function.
- Add a package test in `ScriptRuntimeTests` that fails when a function of the `uniterm` module has no row, or a row
  names no function. It reads `ScriptLint.moduleFunctions()`, which is built from the arrays that register the module.
  The probe took 0.9 seconds. It cannot check what a row says a function takes or answers.
- The `ask` row takes a struct. `open-form` takes JSON text, so the two rows should not both say "A form".
- Write a form's handle as "a form's handle", with no type.
  [Its type is a bug of its own](20261228-a-question-forms-handle-is-a-number.md).

The `uniterm/browser` and `uniterm/canvas` helpers are outside this fix. The table lists the `uniterm` module.

## Critique on 2026-12-29

A second reader compared the names in the source and the doc, and ran nothing. The thirteen rows are safe to add. Leaving
the browser and canvas helpers out settles what a guideline means, so the user decides that part.

`docs/interface-guidelines.md` says "Every function uniterm offers has a row in the function table". Read as written, it
covers the 54 browser and 12 canvas helpers. Most have a row in a table of their own section:

| Helpers | In a section's table | Only in prose | Nowhere in `docs/` |
|---|---|---|---|
| Canvas, 12 | 12 | 0 | 0 |
| Browser, 54 | 44 | 9 | 1, `await-body` |

### Options

1. **Each module's functions have rows in that module's own table (recommended).** Add the thirteen rows and the ten
   missing browser rows, and say so in the guideline.
2. **Add only the thirteen rows now.** It is right under either reading. The ten browser helpers and the guideline's
   wording stay open.
3. **Put all 66 helpers in "The Functions".** It meets the sentence as written, and repeats 56 rows that can drift.

### For the build

- The test reads only the text between `## The Functions` and the next heading, and fails on a name with two rows. Its
  check that each row names a real function covers only names with no module prefix. Otherwise it would forbid option 3.
- The row for `open-form` changes from "A form", since it takes the form's JSON text and `ask` takes a struct.
- The line on "the `ask-*` functions" that spend a question turn misses plain `ask`, which spends one too.

## Triage, 2026-12-30

Still a bug, by a trace. Nothing was built or run. The table is now on lines 890-925 of `docs/scripting.md` and still has
32 rows. The thirteen functions named under "Triage, 2026-12-29" still have none. The `ask-*` mention is on line 823.

A search of `spec/adr/` and the Decision Logs under `spec/proposals/` found no entry on whether the browser and canvas
helpers need rows in "The Functions" or in a table of their own module. A search of the package tests found none that
reads the table. The rule on line 122 of `docs/interface-guidelines.md` came in the commit "Add script and program
interfaces to the interface guidelines", whose message does not say which modules the sentence covers. The open design
decision stands. The recommendation is option 1 under "Options".
