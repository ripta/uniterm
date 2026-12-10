# The docs say typed numbers miss the presenter on AZERTY, and keypad digits reach it

**Status:** open
**Validation:** not confirmed; traced through the code. No real keypad on an AZERTY layout was driven, and what a
keypad key event carries is AppKit's.
**Found:** 2026-12-10, while writing hand-check guides

## Observed

Two texts tell an AZERTY user that typing a slide number does not work:

- `docs/scripting.md:942-943`: "On a layout whose digits need Shift, such as AZERTY, typed numbers do not reach the
  presenter, and the index is the way to jump."
- `spec/proposals/UTERM-029-presentation-extras.md:214-215`: "On a layout whose digit row needs Shift, such as AZERTY,
  typed numbers do not reach the presenter, and the index with its highlight is the way to jump."

By the code, a digit typed on the numeric keypad reaches the presenter on every layout. The keypad needs no Shift. So
Go to Slide by number works for an AZERTY user with a keypad, and the docs say it does not. Only the digit row is out.

## Cause

`MainWindowController.controllerKeyTarget(for:)` in
`Packages/UnitermKit/Sources/WindowKit/MainWindowController+Keys.swift:227` builds the chord from the characters the
key types and the event's modifiers. `KeyChord.modifierMask` in
`Packages/UnitermKit/Sources/AppletKit/KeyChord.swift:12-13` keeps Command, Option, Control, and Shift. Its comment
says "Caps Lock, Fn, and the numeric-pad flag are not part of one."

A keypad 5 types "5" with the numeric-pad flag and no Shift. The mask drops the flag. The chord is a plain "5", which
equals the presenter's bound digit.

The code follows UTERM-024's rule: "A key is matched by the characters it types ignoring modifiers, as menu items
are" (`spec/proposals/UTERM-024-controller-input-channel.md:863`). So the code looks right, and the two sentences are
too broad. UTERM-029's milestone check at line 311 already says "the top row".

`ControllerKeyTests/testTheDigitRowAndTheGoToSlideKeysSpellAsThemselvesAndAShiftedDigitIsAnotherKey` proves the digit
row half. `ControllerKeyRouteTests` sends the numeric-pad flag with arrow keys only, at line 122. The one other test
file that names the flag is `HistoryPanelTests`. So no test sends a keypad digit to a controller's key.

## Repro

Not run.

1. Choose an AZERTY input source, on a keyboard with a numeric keypad.
2. Run `uniterm run examples/presenter/presenter.janet examples/presenter/deck.md` and focus the slide pane.
3. Type a slide number on the keypad and press Return.
4. Expected, by the docs: nothing reaches the presenter. Actual, by the trace: the status bar shows the number and
   Return jumps.

A package test that sends "5" with `.numericPad` through `ControllerKeyRouteTests`' rig pins uniterm's half. The real
event's contents need a real keypad.

## Fix

- Narrow both sentences to the digit row, and say that keypad digits work on every layout. In UTERM-029, which is
  implemented, that is a correction of fact. Add the keypad test above so the claim stays true. This is the fix that
  matches UTERM-024's rule.
- Keep the docs and stop keypad digits from matching, by making the numeric-pad flag part of a chord. This breaks
  UTERM-024's rule of matching by the typed character. Arrow keys carry the same flag, so every arrow binding would
  need care. It also takes away a route that works.

UTERM-029's `**Revisit:**` line at 229 ties the digit row to a later layout-aware key kind. That stays as it is.
