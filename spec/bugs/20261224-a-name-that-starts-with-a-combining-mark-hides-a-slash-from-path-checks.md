# A name that starts with a combining mark hides the slash before it from path checks

**Status:** open
**Observed:** 2026-12-24
**Estimate:** medium; no open design decisions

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

## Triage, 2026-12-28

Still a bug. Package probes in the VM reproduced the following. The probes were removed afterwards.

- With a read scope on the home folder, `ScopedLookupOpen` opened `Documents/<mark>a` and `Documents/<mark>d/inner`.
  `Documents/plain` was refused. Here `<mark>` stands for U+0301. `ProtectedLocations.place` found no place for
  either marked path. So the whole tree under a marked folder in a protected place is open, not only a file directly
  in it.
- `ConfinedFile`, through a link to `/dev`, answered `leavesVolume` for `dev/nothing` and `missing` for
  `dev/<mark>nothing`. The lookup crossed the mount. The automount of `/net` is traced, not run.
- `ConfinedFile.components` took `/<mark>nothing` as relative, and `hasPrefix("/")` was false for it.

Contracts broken:

- `ProtectedLocations.swift` lines 3 to 8: a scope of `~` reaches everything under it except the protected places.
- `ConfinedFile.swift`, the doc comment on the type: the walk stays on the folder's volume, and no mount runs.

Claims that did not hold:

- A walk in `ScopedLookupOpen` does not look up a hidden `..` outside the scope. `../<mark>secret` and
  `../<mark>absent` both answered `unchecked` with "Invalid argument", and no helper was asked about either. Nothing
  about the file leaks.
- `ConfinedFile` opening `../<mark>up.txt` is allowed anyway, since a `..` on the same volume is accepted.
- The refused absolute path needs a marked name directly in `/`, which a user can hardly create on macOS.

Fix: split on the slash byte and test the first byte, in one dependency-free target that every site calls, as
`AtomicFile` and `KeptFile` are. Cover every site that reads a string as a kernel path, `contains("/")` in
`HelperImageFolderLookup.swift` included.

Not verified: `ControllerDescriptor` judges coverage with `plainComponents`. By the split alone,
`/approved/../<mark>x` counts as inside `/approved`. Whether a run can then read it was not traced. The fix closes it.

Regression tests: `ProtectedLocations` through `plainComponents` in `PathRelativePartTests`, the `/dev` link and the
absolute name in `ConfinedFileTests`, and the home-folder open in `ScopedLookupOpenTests`.
