# The async continue-after-failure check misreads strings and `async` calls

**Status:** open, not confirmed
**Validation:** not confirmed. Read from the script. No file in the tree trips either case today.
**Observed:** 2026-12-12, by the agents that wrote and checked `scripts/check-async-continue-after-failure.sh`

## Observed

The check strips comments, then looks for two words in what is left. It does not track string literals, and it does
not tell an `async` method from another use of the word.

- A false pass. A string literal that holds `/*` opens a comment for the stripper. The rest of the file is then
  hidden, so a `continueAfterFailure = false` or an `async` method after it is not seen.
- A false alarm. `\basync\b` matches a call such as `DispatchQueue.main.async`. A file under `UITests` fails on any
  `async` word, so a UI test file that calls it would fail the check. A package test file that sets
  `continueAfterFailure = false` and calls it would fail too.
- A false alarm. The word `async` inside a string literal counts the same way.

## Repro

Not run. Add a line with `DispatchQueue.main.async { }` to a file under `UITests`, and run
`make check-async-continue-after-failure`.

Expected: the check passes, since no test method is async. Actual, by reading: it fails and names the file.

## Fix

Small. Skip string literals as `scripts/check-no-setenv.sh` does, and match `async` only in a function signature. Add
a self-test case for each of the three.
