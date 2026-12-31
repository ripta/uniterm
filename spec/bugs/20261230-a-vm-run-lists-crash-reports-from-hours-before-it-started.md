# A VM run lists crash reports from hours before it started

**Status:** open
**Validation:** not confirmed; the reports and their times were read, and the cause was not found. A run in the VM
that prints each report's modification time beside the marker's would settle it.
**Purpose:** a VM run copies back the crash reports written since it started, so that a crash of uniterm fails the run
and a crash of another process is read and judged, per "UI Runs and Other Apps" and "Where UI Tests Run" in
`CLAUDE.md`, and the marker in `scripts/ui-test-vm-guest.sh:69-95`.
**Reach:** anyone who runs a `make` target in the VM and reads the crash reports the run names. Three runs in a row on
2026-12-30 listed the same two reports.
**Observed:** 2026-12-30

## Observed

A run in the VM `uniterm-ui` ends by listing the crash reports "written since the marker". On 2026-12-30, three runs
of `scripts/run-ui-tests-in-vm.sh test-ci fmt-check lint` each listed these two:

- `xctest-2026-12-30-161128.ips`, whose `captureTime` is `2026-12-30 16:11:28 +0000`
- `xctest-2026-12-30-185655.ips`, whose `captureTime` is `2026-12-30 18:56:55 +0000`

The runs started at about 22:04 UTC on 2026-12-30, about 00:30 UTC on 2026-12-31, and about 02:25 UTC on 2026-12-31.
So each report was captured hours before the run that called it new. The first of the three runs also listed
`xctest-2026-12-30-220449.ips`, which fits its own time. The two later runs listed no report of their own, though
`make test-ci` aborts stand-in processes named `xctest` on every run.

Both reports are from `make test-ci`'s watchdog fixtures: a process at `/private/var/folders/*/xctest`, ended by
`SIGABRT`. Neither names uniterm, so no run failed for them.

## Cause

Unknown. `scripts/ui-test-vm-guest.sh:91` copies each `*.ips` file under the VM's `~/Library/Logs/DiagnosticReports`
that `find -newer "$marker"` returns. The marker is a file made at line 69, just before `make` runs. Two readings fit
what was seen, and neither was checked:

- macOS wrote to the two old reports again after the marker was made, which moved their modification time.
- The VM's clock was behind when the marker was made, or moved during the run.

Neither explains why the two later runs listed no report of their own.

## Repro

Not reproduced on purpose. The three runs above were ordinary checks. The copied reports of the last one are in
`.build/ui-test-vm/uniterm-ui/crash-reports`. Expected: a run lists only reports captured after it started. Actual:
it lists two captured 6 to 10 hours earlier.

## Fix

Find the cause first. Print each report's modification time and the marker's in one run. If macOS rewrites old
reports, compare each report's `captureTime` with the run's start, and not the file's time. If the clock is at fault,
the marker cannot be trusted either, and the run needs another way to tell its own reports.

The risk it carries: a report that names uniterm would fail every later VM run that lists it again, though uniterm
did not crash in that run. And a run whose own reports are missing from the list would pass over a real crash.
