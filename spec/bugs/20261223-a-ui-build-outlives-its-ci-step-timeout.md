# A UI test build that reaches its CI step's timeout keeps running

**Status:** open
**Validation:** not confirmed; traced from the recipe. No CI run has shown it.

## Observed

When the `app` shard's test step reaches its 38-minute timeout while the test bundle still builds, the build would not
stop with it. `xcodebuild build-for-testing` would run on under the steps that follow, until the job ends.

No tests run at that point, so the kept log and the results are not affected. The cost is a build that holds the
runner's processors while the later steps run.

## Cause

The `test-app-shard-here` recipe in the `Makefile` runs `$(XCODEBUILD_TEST) build-for-testing` directly. A step's
timeout ends the step's shell, not what the shell started. The test run itself is now ended by
`scripts/run-ui-tests.sh` at `UNITERM_UI_DEADLINE`, and the build runs outside that script.

A build that ends after the deadline is covered. The script then starts no test command, and fails.

## Repro

Not tried. It needs a shard whose build outlasts the step's limit.

## Fix

Run the build under something that ends it at the same deadline. This needs a design call:

- The recipe runs the build through a small script that ends its command at `UNITERM_UI_DEADLINE`.
- `scripts/run-ui-tests.sh` gains a mode that only applies the deadline, without the screen lock, the session check,
  and the list of reaches.
- Leave it. The job's own limit ends the build, and nothing reads a build's partial output.
