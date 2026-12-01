# An App Shortcuts remap of Undo stops working while a text field is being edited

**Status:** fixed 2026-11-29
**Fixed:** 2026-11-29
**Estimate:** small once the design is chosen. Non-trivial decision: whether Edit > Undo and Redo keep a fixed title, or
keep the retitling and gain a separate route for a remap. It is a user-visible tradeoff and the proposal conflicts with
itself, so it needs a design call.

## Observed

A UI test launches uniterm with an App Shortcuts remap of Edit > Undo to Control-Option-Command-U, passed as
`-NSUserKeyEquivalents`. It types into the New pane launcher's filter field. Edit > Undo then reads "Undo Typing".
Control-Option-Command-U undoes nothing, and the filter field keeps focus. The test waits for each menu to close
before it presses the key, so the key does not land in a closing menu.

The test is `ShortcutOwnershipUITests/testARemapOfUndoStillUndoesWhileTheItemIsRetitled`. It wraps this one assertion
in `XCTExpectFailure`, so it fails once the bug is fixed.

## Cause

uniterm builds Edit > Undo as "Undo", and AppKit retitles it to the field's own undo title, such as "Undo Typing",
while a field holds an edit. App Shortcuts matches a menu item by its title, and the remap names "Undo". So the remap
does not match the item while it reads "Undo Typing".

UTERM-013's Decision Log entry "2026-11-02: Edit > Undo title" says this may happen, and that it was not verified
against macOS. The same proposal says "A user's remap always wins, over uniterm's defaults and applets' alike". It also
gives Reopen and Close fixed titles so a remap keeps matching. The two statements conflict for Undo.

## Options

- Keep the Undo item's title fixed at "Undo", as the decision first said, so a remap always matches. The menu no
  longer names what the undo will do.
- Keep the retitling, and have uniterm look up the user's remap of "Undo" itself and route the key to the item
  whatever its title. That is the same idea as uniterm picking the remapped item on a key conflict.
- Accept it, and amend UTERM-013 to say a remap of Undo works only outside an edit.

## Triage notes (2026-11-28)

Reproduced. `make test-app-select UI_TESTS='ShortcutOwnershipUITests/testARemapOfUndoUndoesOnceTheItemReadsUndoAgain'`
passes, and its strict `XCTExpectFailure` only passes when the remapped key did not undo. The test name above replaces
the older name in "Observed", which no longer exists.

The retitle is uniterm's own code, not AppKit's. `MainWindow.validateMenuItem` in
`Packages/UnitermKit/Sources/WindowKit/MainWindow.swift` sets `item.title` to the active undo manager's
`undoMenuItemTitle` and `redoMenuItemTitle`. The item is built as "Undo" in `editMenuItem()` in
`Packages/UnitermKit/Sources/WindowKit/Menu/CommandMenu.swift`. The UTERM-013 log entry calls this standard AppKit
behavior, which is not accurate for this item.

Redo is affected the same way, since it is retitled to "Redo Typing". A remap of Redo is not covered by the test.

Why the decision is not trivial. Fixing the title is a two-line change and restores "a user's remap always wins", the
same way Reopen and Close keep fixed titles. It also drops the "Undo Typing" label, which the proposal's as-built text
and the UI test both rely on. Routing the remap separately keeps the label but needs uniterm to read the user's
key-equivalent defaults for "Undo", which App Shortcuts does not document, and the menu still would not show the key.
Which behavior wins is the user's call.

## Triage 2026-11-29

Still reproduced. `ShortcutOwnershipUITests/testARemapOfUndoUndoesOnceTheItemReadsUndoAgain` passed with its strict
`XCTExpectFailure`, so the remapped key did nothing while the item read "Undo Typing".

The retitle shows only after the Edit menu has been opened. A remap pressed before the menu has shown the item still
matches, because the item holds its built title until the menu validates it. The first regression test missed the bug
for that reason. The kept test opens the Edit menu first.

The user chose fixed titles. The regression test `testARemapOfUndoAndRedoWorksWhileAFieldHoldsAnEdit` failed before the
fix with "the remapped key did not undo while the field held an edit".

Fix note: `MainWindow.validateMenuItem` in `Packages/UnitermKit/Sources/WindowKit/MainWindow.swift` no longer sets the
titles of Edit > Undo and Edit > Redo. Both keep their built titles, so a remap of either matches while a field holds an
edit. The menu no longer says "Undo Typing". The old test was replaced, and UTERM-013's text and Decision Log say so.
