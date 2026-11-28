# A map fitted to a clicked cluster is never saved, and leaves a stale gesture mark

**Status:** fixed 2026-11-28
**Fixed:** 2026-11-28
**Estimate:** small. No design decision is open.

## Observed

A package probe on 2026-11-28 put a map applet in a window, called `noteUserGesture()`, selected a 5-member cluster
through the map delegate, and ran the run loop for 2 seconds. The map showed the fitted region, centered near
37.7008, -122.30. `describe().region` stayed nil, so the fitted region would not be saved. The view's
`userIsMoving` flag stayed true afterwards.

## Cause

In `Packages/UnitermKit/Sources/MapViewerApplet/MapViewerView.swift`, `expand` (around lines 525 to 536) fits the map
to the cluster's members. `show(region:)` clears `userIsMoving`, and MapKit reports the region change synchronously
inside `setRegion`, so that settle passes. The `noteUserGesture()` call that follows then sets a mark that no settle
consumes. The next unrelated region change can be saved as the user's.

## Fix

Report the fitted region the way `fitPins` does, through `regionSettled`, and do not set the gesture mark. A package
test that selects a cluster and checks `describe().region` and the gesture flag catches it.

## Fix note

`expand` now reports the fitted region through `onRegionSettled`, the way Zoom to Fit Pins saves its fit, and sets no
gesture mark. `MapMarkerTests/testSelectingAClusterFitsTheMapToItsMembersAndSelectsNothing` failed on both counts
before the fix: no settle was reported, and the mark stayed set.
