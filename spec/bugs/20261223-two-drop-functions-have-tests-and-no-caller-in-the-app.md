# Two drop functions have tests and no caller in the app

**Status:** open
**Observed:** 2026-12-23, by reading the code while writing hand checks

## Observed

`replaceSource(withDropped:)` and `raiseRefusedDropBanner(_:)` in
`Packages/UnitermKit/Sources/AppletKit/SourceReplacing.swift` have no caller under `App/` or
`Packages/UnitermKit/Sources/`. A search for either name there finds only the two definitions and one doc comment.

About 90 calls in the package tests go through `replaceSource(withDropped:)`, in the image, map, data, and text
viewer tests and in `WindowKitTests`. `LoadFailureBannerTests` calls `raiseRefusedDropBanner` twice.

## The path a real drop takes

Each viewer's view calls its `onDrop` closure from `performDragOperation`. The applet sets that closure to
`handleDrop`, in its `+Tabs.swift` file. `handleDrop` calls `addTabs(dropped:)`, which opens each dropped file as a
tab. The image, map, data, and text viewers all do this. None of them reaches `replaceSource(withDropped:)`.

## Why it matters

The tests that call `replaceSource(withDropped:)` prove a swap that a drop no longer makes. Some of them may still
prove what Open does, since both share `startChosenSwap`. Which tests have a twin on the tab path was not checked. The
doc comment on `replaceSource(withChosen:)` still says the dropped variant posts the warning "for a drop".

## Repro

1. Run `grep -rn -E "withDropped|raiseRefusedDropBanner" App Packages/UnitermKit/Sources`.

Expected: a caller in a drop handler. Actual: the definitions and one doc comment.

## Fix

One design call: what the tests should go through.

- Move each test to `handleDrop` or to `replaceSource(withChosen:)`, by what it proves, and delete the two functions.
  A test with a twin on that path is retired.
- Keep the functions as the tests' entry point, and say so in their doc comments. The tests then prove a path the app
  does not take.
