# A question form's handle is a number, where a handle is a string

**Status:** open
**Validation:** traced through the code, not run

## Observed

`open-form` answers `:form` as a whole number. `docs/scripting.md` calls it "The form's handle".

## Expected

`docs/interface-guidelines.md` says "A handle is a string. A caller keeps it and passes it back, and never reads meaning
into it."

## Who hits it

Authors of scripts that keep or build a handle. A script that passes the value back as it came works. No data is lost.

## Cause

`formAnswer(handle:placed:)` in `Packages/UnitermKit/Sources/ScriptHost/ScriptQuestions.swift` writes the number.

## Fix

Answer a string, and take a string back wherever a form is named. It changes a script-facing type, so the user confirms
it. Decide it with
[the two viewers' handles](20261224-a-handle-is-a-number-in-two-viewers-and-a-string-elsewhere.md), which break the same
line.
