# A UI Test Step Stopped by Its Timeout Keeps Running Its Tests

**Status:** fixed 2026-12-23
**Fixed:** 2026-12-23. See "Resolution".
**Estimate:** medium; no open design decisions

## Observed

When a CI `app` shard's test step reaches its 38-minute timeout, the UI test run does not stop with it. The steps after
it run while the tests still run.

- The follow-up step "Collect kept log if test step did not complete" reads the system log while tests still write to
  it. Its kept log ends before the run does.
- The upload step can pick up an `.xcresult` bundle that is still being written.
- If a late test fails, `scripts/run-ui-tests.sh` can still collect its own kept log, to the same path, after the
  follow-up step has written it. This was traced from the script, and was not observed.

## Repro

Run 48966876233 on `space-armada/uniterm`, job `app (0)`, attempt 1, on 2026-12-12. Times are UTC.

- 11:47:09.6: the job log says "The action 'Shard 0 of 3' has timed out after 38 minutes."
- 11:47:22.0: the kept log still holds the runner's mark for a new test.
- 11:47:25.8: the kept log ends. The follow-up step read it from 11:47:27.3 to 11:48:07.7.
- 11:47:54.6: the larger `.xcresult` bundle's test action finishes. All 156 of its test runs passed.
- 11:48:07.8: the upload starts. It carries that bundle, which finished 13 s earlier. It finished in time only because
  `log show` took 40.5 s.

The job log shows 147 tests passed, and stops inside the 148th. So the job log and the bundle disagree on how far the
run got.

The evidence sits in `.build/m7-evidence/`, `.build/m7-run.json`, and `.build/m7-job-0.log` on the machine that read
it. The artifact expires on 2026-12-19.

## Cause

The step's timeout ends the step's shell, not the `xcodebuild` it started and the test runner under it. The comment in
the follow-up step of `.github/workflows/ci.yml` assumes the timeout stopped the run.

## Options

This needs a design call.

- The follow-up step waits, with a bound, for `xcodebuild` and the UI test runner to exit, before it collects and
  uploads. The kept log then covers the whole run. The job's time limit must hold the wait.
- The follow-up step ends `xcodebuild` and the runner first, then collects. The kept log ends where the run was
  stopped, and the bundle is whatever was written by then.
- `scripts/run-ui-tests.sh` keeps its own deadline below the step's limit. At the deadline it ends the run, collects
  the log, and exits, so the step's timeout never fires. One process then owns the run's end, locally and on CI.

## Found by

UTERM-060 M7, which read this run as the proof that the evidence uploads at the test step's time limit.

## Resolution

Triage run on 2026-12-23. The cause is reproduced away from CI, and fixed with the third option.

- Reproduced: `scripts/run-ui-tests.sh` ran a command that sleeps for 40 s. A SIGTERM or a SIGINT to the script left
  the script and the command running 4 s later. A SIGTERM to the `lockf` that wraps the script ended `lockf` alone.
  The script trapped both signals, and a shell holds a signal until its foreground command ends.
- The third option is the complete one. Between a CI step and `xcodebuild` sit a shell, two `make` runs, two scripts,
  and `lockf`, and none passes a signal on. So only the script that starts the run can end it. The package tests'
  `scripts/run-swift-tests.sh` owns its run's end the same way.
- Fix: `UNITERM_UI_DEADLINE` names a time at which the script ends its run, keeps the log, lists the reaches, and
  fails. The shard's test step in `ci.yml` sets it 35 minutes ahead, under the step's limit of 38. A run that starts
  past its deadline starts no test command.
- The script now runs its command in the background and waits on it. A SIGINT or a SIGTERM to the script ends the run
  the same way a deadline does.
- Ending the run ends the command, each process that was under it, and each process that runs from the build's
  products folder. The system starts the UI test runner and the app under test, so neither is under `xcodebuild`.
- Proof on a real run, in the VM: `BrowserFullscreenUITests` with a deadline 120 s ahead stopped in its third test.
  `xcodebuild` printed `BUILD INTERRUPTED`. Three processes from the products folder still ran, and were ended. The
  kept log was written, the reaches were listed, and the run failed. No crash report was left.
- Fixtures in `scripts/test-ci.sh` cover a SIGTERM, a deadline reached, a deadline already past, a deadline far
  ahead, a value that is no time, a process from the products folder, and output that cannot be written. The SIGTERM
  one failed first, with the script still running after 30 s. A check holds the shard's deadline 3 minutes under its
  step limit.
- The older SIGTERM fixture no longer releases its command after the signal. The script now ends that command, and a
  release written after it would wait for a reader that is gone.
- Files: `scripts/run-ui-tests.sh`, `scripts/test-ci.sh`, and `.github/workflows/ci.yml`.
- Checks: `make test-ci`, 274 passes, and `make lint`. `RequestLogServerUITests` passes in the VM through the
  changed script. The script also ends a held command under macOS's bash 3.2, by SIGTERM and by a deadline.
- Not covered: the shard's `build-for-testing` runs outside the script. See
  [20261223-a-ui-build-outlives-its-ci-step-timeout](20261223-a-ui-build-outlives-its-ci-step-timeout.md).
