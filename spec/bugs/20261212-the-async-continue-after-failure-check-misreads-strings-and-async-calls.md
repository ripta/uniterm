# The async continue-after-failure check misreads strings and `async` calls

**Status:** fixed 2026-12-16
**Fixed:** 2026-12-16
**Estimate:** small; no open design decisions, since the bug records the fix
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

## Fix 2026-12-16

Self-test cases reproduced all three first. A string that holds `/*` hid a later setting and async test, so the
check passed them. A sync UI test that calls `DispatchQueue.main.async`, and the word `async` in a string, were each
rejected. A sync method that takes an `() async -> Void` parameter was rejected too.

- `scripts/check-async-continue-after-failure.sh`: the scanner skips string literals, raw strings, and multi-line
  strings, and reads code inside an interpolation, as `scripts/check-no-setenv.sh` does. A file that ends inside a
  string or a comment fails, since the rest of it went unscanned. A declaration counts as async only when `async`
  follows its parameter clause. That covers `func`, `init`, and `subscript`, and skips their generic clauses.
- The self-test gained six cases: the three from this bug, a parameter of async function type, an async `init`, and a
  file that ends inside a string.

The check still passes on the tree, as it did before.
