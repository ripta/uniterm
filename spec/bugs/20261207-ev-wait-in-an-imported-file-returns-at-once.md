# An `ev/` wait at the top of a file loaded by Janet's `import` still returns at once

**Status:** open
**Estimate:** small; one design decision, whether such a wait fails or is allowed.
**Observed:** 2026-12-07, while fixing `20261206-ev-sleep-returns-at-once-in-scripts.md`
**Validation:** reported by the fix's implementer from the code. Not reproduced.

## Observed

The host now runs Janet's event loop after each top-level form of a script, a package entry, and a REPL entry. A module
that a package loads through the host's own loader fails its import by name when it waits while it loads. A plain file
loaded through Janet's own `import` takes neither path. A top-level `(ev/sleep 1)` in such a file still returns at once,
and the rest of that form is dropped with no error, as before the fix.

## Fix

Either fail the import the same way the host's package loader does, with a message that names the file and says to
call `ev/` functions from a function, or refuse to let Janet's own loader run when the host's loader applies. Check
first whether a script can reach Janet's file `import` at all under the default sandbox, which denies file reads.

## Repro

Write `mod.janet` holding `(ev/sleep 1) (print "after")` beside a script that runs `(import ./mod)`, with file reads
allowed. The import returns with no pause.
