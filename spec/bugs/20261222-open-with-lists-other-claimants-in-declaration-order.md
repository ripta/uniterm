# Open With lists the applets after the winner in declaration order, not by specificity and rank

**Status:** fixed 2026-12-28
**Fixed:** 2026-12-28. `FileRouter.candidates` now orders the applets after the winners by specificity and rank. See
"Fix note".
**Estimate:** small; no open design decisions

## Observed

The Open With chooser lists the winning applet first, then every other applet that claims the file's type. The doc
comment on `FileRouter.candidates` says the others come "by specificity and rank". The code lists them in the order
the catalog declares them. An applet that claims a broad type can then sit above one that claims the file's exact
type.

The mismatch was found by reading the code. It was not run. The shipped catalog may not yet hold a type where the two
orders differ.

## Cause

`candidates(forType:)` builds the others with `applets(of:in:)` (`FileRouting/FileRouter.swift:151`). That helper
filters the declaration list, so it keeps the declaration order (`FileRouting/FileRouter.swift:204`). Nothing sorts
the result by specificity or by rank.

## Repro

Read `FileRouter.candidates` and `FileRouter.applets(of:in:)`. Expected, by the doc comment: the others are ordered by
specificity and rank. Actual: they are in declaration order.

A test would declare two non-winning applets for one file type, the broader claim declared first, and read
`candidates`.

## Fix

This needs a design call between two behaviors.

1. Sort the others by specificity and then rank, as the comment says. The chooser's order changes for any type where
   the two orders differ.
2. Keep declaration order and correct the comment. The chooser stays as it is, and the order carries no meaning.

UTERM-087 adds a second alternate claim on folders, so the order will show to users once it lands.

## Triage 2026-12-28

Reproduced by a run in the VM. `testCandidatesListEveryDeclaringAppletWithTheLikeliestFirst` passes, and it asserts
`map, data, table` for GeoJSON. `data` claims text and `table` claims JSON. JSON is the more specific of the two, so the
comment's order is `map, table, data`.

No shipped type shows the difference today, by reading the declarations in `Sources`. Only folders have three
claimants, and all three claim `public.folder` itself. Two claimants have only one order. The "once it lands" line
above does not hold: the File Explorer's folder claim has landed and changes no order.

The design call under "Fix" is settled by the code's own docs. `candidates` and `OpenWithModel.candidates` both say the
likeliest comes first, and `candidates` says the rest follow by specificity and rank. The fix restores that.

- Order: take `best` of the remaining claims, append its applets, drop their claims, and repeat. This is the router's
  own rule, so no second ordering exists.
- Equal claims: they keep declaration order, as the winners do today.
- An applet with several claims is listed once, at its best claim.

The fix touches `FileRouting/FileRouter.swift` and `Tests/FileRoutingTests/FileRouterTests.swift`. The test named above
asserts the wrong order, so its expected list changes.

## Fix note

`candidates` in `FileRouting/FileRouter.swift` takes `best` of the remaining claims, lists its applets, drops their
claims, and repeats. Applets with equal claims keep declaration order. Claims that yield no best one are listed last,
in declaration order, so no applet is left out. Open With now lists an applet with a narrower claim, or the owner of a
type, above a broader claim or an alternate that the catalog declares earlier.

`testCandidatesListEveryDeclaringAppletWithTheLikeliestFirst` in `Tests/FileRoutingTests/FileRouterTests.swift` failed
on both orders before the fix and passes after it.
