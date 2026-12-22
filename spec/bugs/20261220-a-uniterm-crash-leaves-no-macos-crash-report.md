# A crash of uniterm leaves no macOS crash report

**Status:** fixed

## Observed

When uniterm crashes, nothing lands in `~/Library/Logs/DiagnosticReports`. The process ends with an ordinary exit status,
and `launchd` logs it as `exited due to exit(1)`. The status is the exception type, 1 for a bad access and 6 for a trap.

So every check that looks for a crash report misses a crash of uniterm itself. That covers the check after each UI run, CI's
collection of crash reports, and a user who looks in Console. On 2026-12-20 a crash on closing a fullscreen page looked like a
test that timed out, and it took hours to see that the app had died.

## Cause

libghostty's crash reporter takes the fault before macOS does. It writes a minidump, then ends the process. The dump goes to
`~/.local/state/ghostty/crash` as a `.ghosttycrash` file, and the file appears only when the app next launches. uniterm
neither reads that folder nor says it exists.

Seen in the UI test VM on macOS 26.6.2, where eleven such dumps were read with lldb. The option is `-Dsentry`, which defaults to true on macOS.

## Repro

1. Run a debug build of uniterm outside lldb, and send it a fault, such as `kill -SEGV <pid>`. Whether a signal sent this way
   takes the same path as a real fault was not tried. A real fault does.
2. Look in `~/Library/Logs/DiagnosticReports`. Expected: a `uniterm` report. Actual: none.
3. Launch uniterm again, and look in `~/.local/state/ghostty/crash`. The dump is there.

## Fix

The user chose the first option, which is Ghostty's `-Dsentry` build option set to false. See Fixed below.

This needed a design call:

- **Turn the reporter off in the pinned Ghostty build.** macOS then writes its usual report, with symbols, for every crash,
  and every existing check works. It changes how libghostty is built. Recommended, if the build has an option for it.
- **Leave it on, and collect its folder too.** The UI runs, CI, and the docs would all look in both places. A dump needs
  lldb to read. It shows only after the next launch, so a run would have to launch the app once more to find it.

Either way, a UI run should fail when the app ends without being asked to.

## Fixed

The pinned Ghostty build now passes `-Dsentry=false`, so libghostty's crash reporter is off and macOS writes its usual
report for a crash of uniterm. In the UI test VM, a debug build that took a real fault (the program counter set to 0
through lldb, then detached, so the kernel delivered an `EXC_BAD_ACCESS` at address 0) gained
`~/Library/Logs/DiagnosticReports/uniterm-2026-12-20-205603.ips`, and `~/.local/state/ghostty/crash` held the same
49 files before the fault, after it, and after launching the app again. Before the change, the eleven dumps in that
folder came from this path.

What else changed:

- The artifact key and the manifest in `scripts/build-ghostty.sh` now cover the `zig build` options, so a machine with
  an artifact built with other options rebuilds. The setup action's and the workflow's cache key hash the script too,
  and `make test-ci` checks both.
- `scripts/collect-licenses.sh` skips the `sentry` and `breakpad` packages, which a build with the reporter off
  neither fetches nor links. `make licenses` in the VM dropped exactly those two folders from `Licenses/`.
- A run in the VM and a CI shard now fail when a crash report names uniterm itself, even when every test passed.
  `scripts/report-crash-reports.py` takes `--fail-on-app-crash`. A crash of a helper or of the test runner is still only
  listed, since some tests crash the helpers on purpose.

What stays open:

- A UI run directly on the machine does not fail for a crash of uniterm. It never ran the report script, so the check
  after each run, in `CLAUDE.md`, is still read by hand.
- The `.ghosttycrash` files from builds before the change stay in the VM's folder. Nothing reads them now.
- The proof used a fault injected from outside. It did not show which code path a crash on closing a fullscreen page
  takes, only that any fault now reaches macOS.

## Workarounds

For a build made before the fix, launch uniterm again after an unexplained end and look in
`~/.local/state/ghostty/crash`. Read a dump with `lldb --core <file>`.
