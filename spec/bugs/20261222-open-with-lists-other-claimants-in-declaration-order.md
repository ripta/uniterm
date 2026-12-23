# Open With lists the applets after the winner in declaration order, not by specificity and rank

**Status:** open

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
