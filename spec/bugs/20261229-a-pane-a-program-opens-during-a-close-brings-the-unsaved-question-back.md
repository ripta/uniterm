# A pane a program opens during a window close or a quit brings the unsaved question back

**Status:** open
**Estimate:** not sized; one open design decision, what covers a pane that did not exist when the question was asked
**Validation:** traced in the code, not run.
**Observed:** 2026-12-29, in the reach check of the fix for
[20261222-a-program-that-keeps-editing-a-map-holds-a-close-or-a-quit-at-its-question](20261222-a-program-that-keeps-editing-a-map-holds-a-close-or-a-quit-at-its-question.md)

## Observed

A window close or a quit asks about unsaved map pins, and a program's edits to the maps it covers are refused while it
asks. A map pane the program opens while the question is up is not covered yet. The program can add a pin there. The
close then finds the new pane's unsaved pin and asks again. The new pane is covered from that second question on, so
each further question takes one more new pane.

ADR-14 P15 says no program may hold any part of the user's attention without limit.

## Cause

`UnsavedSettlement.run` in `Packages/UnitermKit/Sources/AppletKit/UnsavedSettlement.swift` tells the parties they are
settling in `beginSettling`, right before each question. It reads the parties again on each pass, so a pane opened
after a question is told only before the next one. An edit there in between is accepted, and is unsaved work on the
next pass.

A program's opens are bounded by the opening budget in `ProgramBudget`, which the reach check read as six turns and
then one every ten seconds. So the questions come at that rate at most, with no limit on their number.

## Repro

Not run. A package test could settle a window with one unsaved map, and have each question open a new map pane through
the host and send it `add-pin`, then count the questions.

## Fix

One design call: what covers a pane that did not exist when the question was asked.

- Have the window tell a new applet that it is settling when it is made during a settlement. The settlement would need
  to say when it starts and ends, and the window would need to keep that.
- Refuse a program's opens in a window while its close or the quit asks. This delays an allowed action that ADR-15 C3
  does not cover, so it needs a carve-out of its own.
- Keep it. The opening budget bounds the rate, and each question shows a pane the user can see being opened.

## Workarounds

Cancel the close, revoke or end the program, then close again.
