# A screenshot copy that cannot write the clipboard says nothing

**Status:** open
**Validation:** traced through the code. No real failure of the write has been seen, so nobody is known to hit it

## Observed

By the code, when the pasteboard refuses the PNG, a Copy Screenshot has already cleared the clipboard. The user loses
what was there, and no message says that the copy failed.

## Expected

A warning, as every other failed screenshot posts. `practices/error-handling.md` in the coding standards asks for
feedback on every error path.

## Cause

`write(_:)` in `Packages/UnitermKit/Sources/WindowKit/Screenshots/ScreenshotService.swift` returns without a word when
`writePNG` answers false, after `clearContents`.

## Fix

Post a warning there. The `writePNG` seam in `ScreenshotCommandTests` can drive the failure.
