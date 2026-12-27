# Names that differ only in Unicode form count as one

**Status:** open
**Observed:** 2026-12-24
**Validation:** a probe showed that Swift calls such names equal and keeps one of them in a set. The effects in the app
were traced through the code, not run.

## Observed

A name such as `café` can be written with one character for the `é`, or with an `e` and a combining accent. The bytes
differ. APFS treats both as one name. A volume that compares bytes, as some network mounts may, can hold both as two
files. uniterm still treats them as one there:

- A program approved to read one folder asks for the other. The request counts as covered, so no question is asked.
- An open inside the second folder is looked up in the first, so a file other than the one named opens.
- "Allow in this pane" for one program or folder also covers a launch that names the other.
- The image viewer lists only one of two such images, or moves the selection from one to the other.

## Cause

- `key(_:)` in `Packages/UnitermKit/Sources/SourceAccess/PathComparison.swift` always normalizes, even for
  `.exact`. Its doc comment says a spelling can neither widen nor narrow a scope. `isCovered(by:)` in `ReadScope.swift`
  and the root lookup in `ScopedOpen.swift`, both beside it, compare through it.
- The maps of resolved folders are keyed by `String`. They are in `ReadScope.swift`, `ScriptHost/ScriptConsent.swift`,
  and `ScriptHost/ScriptHost.swift`.
- `Grant.covers` in `WindowKit/ExecLaunchAuthority.swift:48` compares the program and the folder with `==`.
- `ImageViewerModel/ImageListing.swift:31` and `:61`, `FolderListing.swift:52` beside it, and
  `ImageViewerApplet/ImageViewerApplet+Prefetch.swift` compare names with `==` and a `Set<String>`.

## Repro

Not run, since APFS cannot hold both names. On a volume that can, make both folders, approve a controller for one, and
have it ask to read the other. Expected: uniterm asks. Actual, by the trace: it reads without asking.

## Fix

Compare launches, map keys, and listed names by their UTF-8 bytes, as the File Explorer does. An exact comparison of
paths needs a design call, since an approval on APFS may be written in either form:

1. Ask the volume whether it tells the two forms apart, and normalize only where it does not. Compare bytes when it
   cannot say. How to ask a volume this is not checked.
2. Compare bytes everywhere. It never widens a scope, and an approval on APFS written in the other form asks again.
3. Keep the behavior. An approval can then cover a folder the user did not see.
