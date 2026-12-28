# A driver's read grant follows a link that is retargeted during its run

**Status:** fixed
**Observed:** 2026-12-28
**Validation:** confirmed by a failing test

## Observed

A driver asks to read a folder that is a link, or that a link later takes the place of, and the user allows it for the
run. While the run is live, the link is pointed somewhere else. The driver's next read reaches the new target, with no
question. A remembered grant for a package driver behaves the same way once it stands.

`docs/scripting.md` says of a driver's remembered read powers, under "Remembered Folders and Links", that they never
follow a link.

## Cause

`DriverReadGrant` in `Packages/UnitermKit/Sources/WindowKit/MainWindowController+DriverRead.swift` keeps the scope with
the paths as the driver wrote them, and no record of what links they led through. The remembered approval is compared
with the real paths, but the grant that then stands holds the written ones. `ScopedLookupOpen` in
`ScopedLookupOpen.swift` resolves each folder of the scope again at every open, and with no record it follows whatever
link stands there. The `resolved` paths the grant also keeps only tell the driver and the applets what was asked about.

## Repro

`testARealFolderThatBecomesALinkDuringTheRunIsNoLongerRead` in `ExecDriverReadTests` allows a driver to read a
folder, moves the folder aside during the run, puts a link to another folder in its place, and reads a file there. On
the unfixed code the driver read the file behind the link.

## Fix

The user decided on 2026-12-28 that a driver's grant follows links as a controller's approval does. A link that the
panel showed is followed wherever it leads later. A part that was a real folder and becomes a link is no longer read.
The grant now keeps what each folder's path was when the panel showed it, and every open is held to that. Remembered
approvals of package drivers and of input folders record the same. See "Remembered Folders and Links" in
`docs/scripting.md`.
