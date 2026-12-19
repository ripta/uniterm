# A UI Test Step Stopped by Its Timeout Keeps Running Its Tests

**Status:** open
**Estimate:** small; one design call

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
