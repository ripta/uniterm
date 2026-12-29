# Names that differ only in Unicode form count as one

**Status:** open
**Observed:** 2026-12-24
**Estimate:** large. Open decisions: how an exact comparison treats the two forms, what an approval already saved in
the other form does, and, if volumes are asked, how to ask one.

## Observed

A name such as `café` can be written with one character for the `é`, or with an `e` and a combining accent. The bytes
differ. APFS treats both as one name. A volume that compares bytes, as some network mounts may, can hold both as two
files. uniterm still treats them as one there:

- A program approved to read one folder asks for the other. The request counts as covered, so no question is asked.
- An open inside the second folder is looked up in the first, so a file other than the one named opens.
- "Allow in this pane" for one program or folder also covers a launch that names the other.
- The image viewer lists only one of two such images, or moves the selection from one to the other.

## Verified 2026-12-28

A temporary package test in the VM, removed afterwards, showed the following. It used path strings and no volume.

- A scope for the composed folder covers a scope for the decomposed one, contains a path in it, and lets
  `ReadAccess.mayShow` disclose a source in it. The last is a second leak: a controller would be told the title and
  directory of a pane whose file is in the other folder.
- `ScopedOpen.start` puts a request for the decomposed folder into the composed root's resolved path.
- A scope cannot list both forms, and the union of two such scopes keeps one directory.
- Two images that arrive in separate scan batches are listed as one. Two in one batch are both listed, and a lookup of
  the second finds the first.

Traced, not run: the approval panel, the walk that opens the file, the launch grant, and the maps of resolved folders.
Those maps are keyed by the folder as written, so two runs that name the two forms share one answer.

## Is it a bug?

Yes, on a volume that can hold both names. The contract is the first line of `PathComparison`'s doc comment: two names
are told equal "as the volume holding them tells them". `testCaseAndNormalizationFollowTheVolume` in
`ScopedLookupOpenRefusalTests.swift` says a file in another normalization opens "exactly when the volume says the names
are equal". `docs/scripting.md`, under "Remembered Folders and Links", says names compare by the folder's own volume
rule. Opening another file than the one named also breaks ADR-19 P1, though that ADR does not say when two names count
as the same.

The case for leaving it: UTERM-015 and the `ReadScope` header say scopes compare "as APFS does". The
`PathComparison` comment gives APFS as its model. On APFS the behavior is right. That does not settle other volumes,
since the code already asks each volume for its case rule.

Who hits it is narrow. On 2026-12-28, ExFAT, UDF, MS-DOS, case-sensitive HFS+, and case-sensitive APFS disk images each
refused the second name. So it takes a file system that compares bytes, such as an NFS share from a Linux server, that
holds both forms side by side. No such mount was tried, and whether macOS's SMB or NFS client keeps the two forms
apart is not checked. A scope must also name a folder inside `/Volumes` or `/Network` to reach a share mounted there.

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

Not run in the app, since no local file system tried can hold both names. On a volume that can, make both folders, approve a controller for one, and
have it ask to read the other. Expected: uniterm asks. Actual, by the trace: it reads without asking.

## Fix

Compare launches, map keys, and listed names by their UTF-8 bytes, as the File Explorer does. An exact comparison of
paths needs a design call, since an approval on APFS may be written in either form:

1. Ask the volume whether it tells the two forms apart, and normalize only where it does not. Compare bytes when it
   cannot say. How to ask a volume this is not checked.
2. Compare bytes everywhere. It never widens a scope, and an approval on APFS written in the other form asks again.
3. Keep the behavior. An approval can then cover a folder the user did not see.
