# A name that starts with a combining mark hides the slash before it from path checks

**Status:** open
**Observed:** 2026-12-24
**Validation:** the string split and the kernel's reading of it were confirmed by a probe outside the app. The effects
in the app were traced through the code, not run.

## Observed

Swift compares and splits text by whole characters. A slash followed by a combining mark, such as U+0301, is one
character, and it is not equal to a slash. Path code that calls `hasPrefix("/")` or `split(separator: "/")` then misses
that slash. The kernel reads bytes, so it still sees one.

Three effects follow, each only for a file or folder whose name starts with a combining mark:

- A walk that checks one name at a time gets two names as one. The names `..` and `x` arrive as a single name that is
  not `..`, and a link in the first half is followed unseen.
- An absolute path whose first name starts with such a mark reads as relative, and is refused.
- A path check that compares names does not see the folder that holds the file.

## Cause

- `names(of:)` in `Packages/UnitermKit/Sources/SourceAccess/ScopedOpen.swift`, and `components(of:)` and `splice` in
  `ConfinedFile.swift` beside it, split by character.
- `plainComponents(of:)` in `PathComparison.swift` does the same, for the read scope and for protected places.
- `hasPrefix("/")` decides whether a path is absolute in those files, the viewers' descriptions, `TerminalLinks`,
  `LayoutRequest`, `ScriptFiles`, `ScriptProtocol`, `ControllerDescriptor`, and others.

By the trace, no file outside a read scope is handed over. `ScopedOpen` judges the opened file's real path at the end,
and a hidden slash there makes the path match no scope. `ConfinedFile` checks the opened file's volume at the end. What
is left:

- A walk can look up names outside the scope before it refuses.
- `ConfinedFile` promises that no mount runs. A Markdown image that names `/net` through a link, followed by such a
  name, is not matched by the list of refused names, so the lookup can start an automount.
- A file with such a name directly in a protected place is not seen as inside that place, so an approved scope that
  holds the place may open it.

## Repro

Split `../` followed by U+0301 and `x` with `split(separator: "/")`. Expected: two parts, the first of them `..`.
Actual: one part that holds a slash byte. `openat` on that part opens the file in the parent folder.

## Fix

Split on the slash byte and test the first byte, through one shared helper that all of these call. Add a test to
`ScopedOpen`, `ConfinedFile`, and `PathComparison` for `..`, a link, a protected place, and an absolute path.

`AppletDirectory`, `DirectoryResolver`, and the File Explorer are already fixed, in "Accept a path whose first name
starts with a combining mark" and "Move through folders and open files in the File Explorer".

No design call.
