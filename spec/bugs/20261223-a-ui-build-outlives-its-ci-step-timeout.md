# A UI test build that reaches its CI step's timeout keeps running

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Estimate:** small; no open design decisions. The build runs through `scripts/run-ui-tests.sh` in a mode that only
applies the deadline, so one script owns it. Whether to fix it at all is the user's call.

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

## Triage on 2026-12-28

The behavior is real. It is not clear that it is a bug.

The limits above are out of date. The shard's test step now stops at 53 minutes, and `UNITERM_UI_DEADLINE` is 50
minutes. A build also ends by itself when it finishes, so it runs until then or until the job ends.

### What was checked

- Run: `make test-app-shard-here` with a fake `xcodebuild`, under a `bash -e` shell standing in for the step. The
  shell was killed with SIGKILL. The fake build ran on to its end.
- Read: the GitHub runner's `ProcessInvoker.cs` signals and then kills only the step's shell. `JobExtension.cs` ends
  orphan processes when the job ends.
- Traced, not run: a build that ends late reaches the class list, which goes through `scripts/run-ui-tests.sh`. Past
  the deadline that script starts no command and fails, so no test runs.
- No CI run has shown a build reaching the step's limit. The app build and class list took 6.4 minutes on 2026-12-28,
  in `spec/flaky-tests.md`. Only a build that hangs, or runs about eight times longer, gets there.

### Is it a bug?

No contract is broken. The comments in `.github/workflows/ci.yml` and `scripts/run-ui-tests.sh` promise an end for the
tests and for the run the script starts. Neither promises one for the build. No doc says the build may run on, either.

No harm was found. The job has already failed. The later steps have nothing from a build to keep or upload, and their
limits add up to 11 minutes. The build takes processors from them during that time, on a job that is failing anyway.

### Design decision

Is this a bug at all?

- Close it, and leave the build to the job's end. Recommended: nothing observable changes with a fix, and a fix adds a
  second path that enforces the deadline.
- End the build at `UNITERM_UI_DEADLINE`. The step would then fail with a message that names the deadline, and no
  build would compete with the later steps. The two shapes are the ones under "Fix".

## Fix on 2026-12-29

The user chose to end the build at the deadline.

- `Makefile`: the `test-app-shard-here` recipe runs the build as `scripts/run-ui-tests.sh --build-only`.
- `scripts/run-ui-tests.sh`: the `--build-only` mode ends its command at `UNITERM_UI_DEADLINE` or on a signal. It
  takes no screen lock, needs no GUI session, and lists no reaches.
- `scripts/test-ci.sh`: one check that the recipe's build runs under the runner, and one that a build past its
  deadline is ended with what it started.

A shard whose build reaches the deadline now fails with "error: the UI test build reached its deadline", and no build
runs on under the later steps.
