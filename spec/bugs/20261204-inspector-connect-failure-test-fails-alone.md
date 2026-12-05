# The inspector connect-failure test fails when it runs alone

**Status:** fixed
**Fixed:** 2026-12-05
**Observed:** 2026-12-04, while probing `swift test --parallel` for the package tests
**Validation:** confirmed. It fails every time it runs alone, and passes in the full serial run that CI makes.

## Observed

`InspectorContractTests.testAConnectThatFailsBeforeAnySessionClosesTheFrontendAndNamesTheFailure` fails at
`InspectorContractTests.swift:303` with this error, after about 20 seconds:

```text
caught error: "InvalidTransition { phase: idle targetPhase: failed(deinit) }"
```

It failed in each of three `swift test --parallel --num-workers 3` runs. `--parallel` runs each test in its own
process. It also fails in a plain serial run of that one test:

```sh
swift test --package-path Packages/UnitermKit \
  --filter InspectorContractTests/testAConnectThatFailsBeforeAnySessionClosesTheFrontendAndNamesTheFailure
```

So the test depends on something an earlier test in the same process leaves behind. Line 303 is the second connect,
which the test expects to start clean after the first one failed.

## What is not known

The cause is not traced. The error names a transition to `failed(deinit)` from `idle`, so an object may be released
while the second connect waits. Whether the product or the test owns the dependency is open. A product cause would mean
that a first inspector connect in a fresh process can fail after an earlier failed connect.

## Why it matters

The package tests run serially today, so CI never runs this test alone. It blocks moving the package tests to
`swift test --parallel`, which cut a local run from about 20 minutes to under 12.

## Fix

"Let a failed connect's close settle before the next connect", in #178. A connect that failed before it built a
session closed the inspector without recording the close time. The next connect then skipped the settle pause WebKit
needs after a close. The test now passes alone, in 0.6 s. Why the full serial run passed before the fix is not traced.
