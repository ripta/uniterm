# An App Shortcuts remap of Undo stops working while a text field is being edited

**Status:** open
**Estimate:** small once the design is chosen. It needs a design call between the options below.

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
