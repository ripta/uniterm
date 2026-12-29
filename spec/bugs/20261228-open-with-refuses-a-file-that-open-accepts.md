# Open With refuses a file that Open accepts

**Status:** open
**Validation:** traced through the code by two readers, not run

## Observed

A file whose own type matches no applet, but whose extension does, opens with Open. Open With says no applet can open it.
An example is a `.md` file that another app has given a type unrelated to Markdown and text.

## Cause

`FileRouter` in `Packages/UnitermKit/Sources/FileRouting/FileRouter.swift` falls back to the types of the file's
extension when the file's own type matches nothing. `candidates(forType:)` has no such fallback, and the Open With path
in `Packages/UnitermKit/Sources/WindowKit/RoutedOpener.swift` passes it only the file's own type.

## Repro

1. In a package test, make a router whose declarations claim Markdown, and a `.md` file whose own type is unrelated.
2. Route the file with Open. An applet is chosen.
3. Ask for the Open With list of the same file.
4. Expected: the applets that Open would consider. Actual, by the code: an empty list, and the file is refused.

## Fix

Give the Open With list the same fallback that Open uses, from one shared place.
