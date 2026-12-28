# A driver's read grant follows a link that is retargeted during its run

**Status:** open
**Observed:** 2026-12-28
**Validation:** traced through the code, not run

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

Not run. A test would allow a driver to read a folder that is a link, point the link at another folder, and send a
command that reads a file there.

## Fix

It needs a design call, on how drivers treat links. The choices include holding the grant to the real paths it was
given for, so that a moved link needs a new run, and following the link as a controller's approval through a link does.
