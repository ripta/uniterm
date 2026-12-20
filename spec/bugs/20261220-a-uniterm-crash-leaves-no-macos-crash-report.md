# A crash of uniterm leaves no macOS crash report

**Status:** open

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

Seen in the UI test VM on macOS 26.6.2, where eleven such dumps were read with lldb. Not checked: which Ghostty build option
turns the reporter on.

## Repro

1. Run a debug build of uniterm outside lldb, and send it a fault, such as `kill -SEGV <pid>`. Whether a signal sent this way
   takes the same path as a real fault was not tried. A real fault does.
2. Look in `~/Library/Logs/DiagnosticReports`. Expected: a `uniterm` report. Actual: none.
3. Launch uniterm again, and look in `~/.local/state/ghostty/crash`. The dump is there.

## Fix

This needs a design call:

- **Turn the reporter off in the pinned Ghostty build.** macOS then writes its usual report, with symbols, for every crash,
  and every existing check works. It changes how libghostty is built. Recommended, if the build has an option for it.
- **Leave it on, and collect its folder too.** The UI runs, CI, and the docs would all look in both places. A dump needs
  lldb to read. It shows only after the next launch, so a run would have to launch the app once more to find it.

Either way, a UI run should fail when the app ends without being asked to.

## Workarounds

After an unexplained end of uniterm, launch it again and look in `~/.local/state/ghostty/crash`. Read a dump with
`lldb --core <file>`.
