# A layout from a newer build is set aside whole, and the newer build never gets it back

**Status:** open
**Validation:** traced in the code, not run in the app

## Observed

Found while reworking ADR-06 and ADR-18. A user runs a newer build, then an older one, then the newer one again. When
the newer build's layout file has a version the older build does not know, the older build sets the whole file aside
and starts a default layout. The user sees a notice that names the kept copy.

When the newer build runs again, it reads the layout the older build saved. Its own last layout stays in the kept copy,
which nothing reads back as a layout.

ADR-18 P1 says a build keeps using the saved data it can read. ADR-18 P2 says the newer build finds its data again.
Before version 1, ADR-18 C3 allows this. From version 1 it does not, unless ADR-18 C1 applies to the change that
raised the version.

## Cause

- `LayoutCodec.decode` throws `newerSchema` when the file's version is above the one the build supports
  (`Packages/UnitermKit/Sources/LayoutKit/LayoutCodec.swift`, about lines 385-387).
- `LayoutStore`'s launch read turns any decode error into an unusable layout
  (`Packages/UnitermKit/Sources/LayoutKit/LayoutStore.swift`, about lines 218-226). `commitMoveAside` (line 241) and
  `moveLayoutAside` (line 307) then rename the file to a kept copy.
- No code reads a kept copy back as a layout. `LayoutDescriptionScan` reads kept copies only to list descriptions.
- One version number covers every kind of change, so an older build cannot tell a small addition from a change to the
  structure every pane hangs from. It treats each newer version as the worst case.

## Repro

Save a layout with a build whose layout version is higher than an older build supports. Start the older build, then
the newer build again. Expected under ADR-18 P1 and P2: the older build uses what it can read, and the newer build
finds its layout again. Actual: the older build opens a default layout, and the newer build opens the older build's
layout.

## Fix

It needs design calls:

- Whether a newer build reads its own kept copy back when it finds one. The options are to restore it, to offer it to
  the user, or to leave it as today.
- Whether a small addition to the outer structure should cost an older build the whole layout. The options are to
  raise the version only for changes the panes depend on, which is the direction a new node kind already took, or to
  keep one version and accept the loss under ADR-18 C1.

Both must be settled before uniterm's version 1, when ADR-18 C3 stops covering this. `docs/saved-state.md` describes
today's behavior.

## Chosen fix

Chosen 2026-12-24:

- A newer build that finds its own kept copy offers it to the user. It restores the copy only when the user agrees. This
  is the first call's option to offer it.
- The layout version rises only for a change an older build cannot safely read around. A small addition is kept unread,
  as a new kind of node already is. This is the second call's first option.
