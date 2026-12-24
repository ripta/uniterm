# Two drop functions have tests and no caller in the app

**Status:** open
**Observed:** 2026-12-23, by reading the code while writing hand checks

## Observed

`replaceSource(withDropped:)` and `raiseRefusedDropBanner(_:)` in
`Packages/UnitermKit/Sources/AppletKit/SourceReplacing.swift` have no caller under `App/` or
`Packages/UnitermKit/Sources/`. A search for either name there finds only the two definitions and one doc comment.

About 90 calls in the package tests go through `replaceSource(withDropped:)`, in the image, map, data, and text
viewer tests and in `WindowKitTests`. `LoadFailureBannerTests` calls `raiseRefusedDropBanner` twice.

## Why it matters

Those tests prove a path the app does not take. A regression in the path a real drop takes can pass all of them. The
doc comment on `replaceSource(withChosen:)` still says the dropped variant posts the warning "for a drop".

Which function a real drop calls today was not traced. Drops changed when the viewers gained tabs.

## Repro

1. Run `grep -rn -E "raiseRefusedDropBanner|replaceSource\(withDropped" App Packages/UnitermKit/Sources`.

Expected: a caller in a drop handler. Actual: the definitions only.

## Fix

One design call: what the tests should go through.

- Move the tests to the function a real drop calls, and delete the two functions. The tests then prove the app's path.
- Keep the functions as the tests' entry point, and say so in their doc comments. The gap between the tests and the
  app's path stays.

Trace the real drop path first. If it is `replaceSource(withChosen:)` with the caller posting the warning, most tests
move over with a small helper.
