# A changed map moves the selection to another pin

**Status:** open
**Observed:** 2026-12-24
**Estimate:** medium; one open design decision, how a pin is recognized as the same one after an edit. See "Critique on
2026-12-28".

## Observed

A selected pin stays selected by its place in the file. When an earlier pin is removed, the next pin takes that place and
becomes the selected one. Remove Pin, or Command-Delete, then removes a pin the user did not select.

It happens when a program removes an earlier pin while the user has one selected, or when an undo adds or removes one.
It also happens after the user removes the selected pin: the next pin is selected, so a second press removes it too. Undo
brings a removed pin back.

## Cause

A pin's ID is its position, set in `Packages/UnitermKit/Sources/GeoData/GeoJSONPins.swift:165`. `replacePins` in
`Packages/UnitermKit/Sources/MapViewerApplet/MapViewerView.swift:754` selects the new pin that has the old pin's ID. The
pin list follows that selection. `locate(_:)` in `GeoData/GeoJSONPatcher.swift` refuses an ID that now belongs to another
pin. It does not help here, since the selection already holds the other pin's own coordinate.

## Repro

Open a map with three pins, select the second, and have a controller remove the first. Press Command-Delete. Expected: the
selected pin is removed. Actual, by the trace: the one after it is removed.

## Fix

Keep the selection only on a pin that is known to be the same one, and select nothing otherwise. The position can be
carried through each edit, since the patcher knows which positions it removed. Comparing the coordinate as well, as
`locate(_:)` does, catches the rest. Two pins at one coordinate need the carried position.

No design call.

## Triage, 2026-12-28

A temporary package test in the VM reproduced it, with three pins A, B, C in a window and the pin list open. The test
was removed afterwards.

- B selected, then A removed by the edit a program's `remove-pin` makes: C is selected. Remove Pin is available, and it
  removed C.
- A removed with Remove Pin, then run again: B was selected, and it removed B too.
- B selected, then a redo that removes A: C is selected.
- B selected with a second pin at B's coordinate after it, then A removed: the second pin is selected.

Corrections to the text above:

- The pin list does not follow the selection. After every redraw it shows none, even when the map keeps the same pin,
  such as after an unrelated Add Pin. `removePins` empties the list, and the reselect runs before the list is filled.
  So a second Remove from the list does nothing. This also needs a fix, in the same function.
- A reload after another program rewrote the file left nothing selected, so reloads are not a route.
- The patcher does not know which positions an undo or redo removed, so carrying positions through edits is not enough.
  Comparing only the coordinate would also drop the selection after the user drags the selected pin.

### Is it a bug?

Yes. The comment on `replacePins` (`MapViewerView.swift:825`) says a selected pin "whose ID is still there stays
selected", and the code does that. But an ID is a file position, not a pin. The patcher says an address "is refused,
never applied to another pin" (`GeoJSONPatcher.swift:11`), and the pin list promises to keep the selection "on the same
pin" (`PinListView.swift:117`). The map shows the moved selection, and Cmd-Z brings a removed pin back. Neither makes
removing a pin the user did not choose intended.

### Fix shape

- Match the selected pin between the old and new pins, in one testable function. A unique stored ID wins
  (`PinAddressIndex.uniqueIDs`). Else an unchanged pin that matches only one way, in file order. Else, when the count is
  the same and only its position differs, the pin now there, which is an edit of it. Else select nothing.
- Select after the list is filled, or select the list's row afterwards, so the two agree
  (`UTERM-016`: a pin selected on the map is selected in the list).

## Critique on 2026-12-28

A second reader traced the estimate through the code and ran nothing. The bug holds, and so do two of its decisions:
nothing is selected once the selected pin is removed, and the pin list is selected after it is filled.

The rule that matches old pins to new ones by content does not hold. It can still select a pin nobody chose:

- The last pin has the stored ID `bus/1` and is selected. A program calls `set-pins` with the prefix `bus` and only
  `bus/2`. The count is the same and only that position differs, so the rule selects `bus/2`.
- Two quick edits reach the map as one change. Removing the last pin and adding another looks like an edit in place.

It also drops the selection when the user relabels one member of a MultiPoint, since that member moves to the end.

### Options

1. **Carry each pin's identity through the edit (recommended by the critique).** The patcher knows which features and
   members an edit cuts, changes, or appends. It returns a map from old positions to new ones. Undo registers the inverse,
   and the maps are combined until the next redraw. A change with no map selects nothing. By the trace it covers every
   case here, and nobody has built a prototype. It touches the patcher, the undo path, and the read path.
2. **A narrower match by content.** When the old pin had a stored ID that is gone, select nothing. Accept a changed pin
   in place only when exactly one edit happened since the last redraw, and it added and removed nothing. It never picks
   a wrong pin in the cases above, and it drops the selection more often.

"Undo and redo swap whole documents" is no reason against option 1. The map is known when the undo step is made.
