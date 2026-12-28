# Two requests waiting on one path can each run their own call, one after the other

**Status:** fixed 2026-12-26
**Fixed:** 2026-12-26
**Observed:** 2026-12-23

## Observed

With the bound full, two requests for one path wait in line. When one slot frees, the first starts and the second stays
in line. If the first call answers before another slot frees, the second then makes a call of its own for the same path.

The two calls never run at once, so "Checks of one path share one check in flight" still holds. The cost is a second
kernel call on a path that may be a dead mount. A mount that answered the first call can have stopped answering by the
second, which then holds a thread and a slot until it does.

## Cause

`finish` in `Packages/UnitermKit/Sources/DirectoryResolution/DirectoryResolver.swift` promotes waiting requests only
while a slot is free. A later request for a path it has just promoted joins that call only if the loop reaches it, and
the loop stops when the slots are full again. `finish` in
`Packages/UnitermKit/Sources/FileExplorerApplet/FolderRealPaths.swift` does the same.

## Repro

Observed in `DirectoryResolver` on 2026-12-23. A test with a bound of one parked a check of one folder, then restored
two File Explorer panes on a second folder, and closed one of them. The code of that run did not yet withdraw a closed
pane's check, so both requests stayed in line. Opening the gate gave these checked paths: the parked folder, the shared
folder, and the shared folder again. Expected: the shared folder once. Two panes that both stay open take the same path
through the code.

`FolderRealPaths` is traced, not run.

## Fix

In both `finish` methods, when a waiting path is promoted, move every other request in line for that path to the same
call. A test per type, with a bound of one and two requests for one path in line, should see one call and two answers.

No design call.

## Fix note

Neither line is left. `DirectoryResolver` has no bound, so every caller of one question joins the lookup that is out.
`FolderRealPaths` no longer exists. The test `testChecksOfOnePathShareOneLookup` pins the resolver.
