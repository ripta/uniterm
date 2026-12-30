# A Photos library whose name ends in U+0600 is not treated as a protected place

**Status:** open
**Purpose:** a read scope never covers a Photos library by containing it, wherever the library sits, per the doc
comments in `Packages/UnitermKit/Sources/SourceAccess/ProtectedLocations.swift` at lines 3 to 8 and 26.
**Reach:** a user who names a Photos library so that its name ends in U+0600, the Arabic number sign, and then approves
a program's read scope on a folder that holds it, such as `~/Pictures`. Such a name is unusual, since the sign normally
stands before digits.

## Observed

The program reads inside the library under the folder's approval, with no question for the library. The approval sheet
does not list the Photos library for a scope directory that is the library or lies in it.

## Cause

`ProtectedLocations.place` at line 116 and `ProtectedLocations.labels(lyingIn:)` at line 171 test
`PathComparison.folded(name).hasSuffix(".photoslibrary")`. U+0600 joins the dot after it into one character, so the
suffix does not match.

## Repro

A Swift probe on the host, on 2026-12-30, with `folded` copied from `PathComparison`:

- `folded("x\u{600}.photoslibrary").hasSuffix(".photoslibrary")`: expected true, actual false. The unfolded name gives
  false too.
- The last 14 bytes of the name are `.photoslibrary`.

The open is traced and not run. `ScopedOpen.allows` refuses a path only when `place` finds a protected place in it, and
for this name `place` finds none.

## Fix

Compare the ending by bytes or by unicode scalars, after the same case folding.

Design call: whether only the library suffix changes, or every test of a file name's ending that compares characters.
