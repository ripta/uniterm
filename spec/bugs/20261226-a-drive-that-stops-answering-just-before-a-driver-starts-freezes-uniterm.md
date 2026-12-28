# A drive that stops answering just before a driver starts freezes uniterm

**Status:** open
**Observed:** 2026-12-26
**Validation:** traced through the code, not run

## Observed

A driver starts in its launch folder. uniterm checks that folder through a lookup helper just before the start. The
drive can stop answering after that check and before the start. uniterm then stops responding until the drive answers or
is unmounted.

## Cause

`ExecDriverChannel.start` spawns the driver on the main thread, and the spawn changes into the folder. See
`begin(_:for:in:)` in `Packages/UnitermKit/Sources/WindowKit/MainWindowController+Exec.swift`, which the check in
`start(_:for:in:)` just before it cannot cover.

## Repro

Not run. It needs a server that stops answering within the few milliseconds between the check and the spawn.

## Fix

Spawn off the main thread, or have the child change into the folder itself after the spawn and report a failure. Both
change how a driver's channel starts, so both need a design call.
