# A changed map moves the selection to another pin

**Status:** open
**Observed:** 2026-12-24
**Validation:** traced through the code, not run.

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
