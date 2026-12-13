# `make test-package-select` breaks when its names hold a pipe

**Status:** open
**Estimate:** small; no open design decisions. Quote each word in the recipe. See "Triage notes"

## Observed

`make test-package-select PACKAGE_TESTS='OpenWithTests|RoutedOpenerTests'` builds the package, then exits 127. No test
runs. Names separated by spaces work.

## Cause

The recipe in `Makefile` adds one `--filter` for each word of `PACKAGE_TESTS`, and passes each word to the shell
unquoted:

    swift test --scratch-path ../../$(SWIFTPM_SCRATCH) $(foreach t,$(PACKAGE_TESTS),--filter $(t))

A `|` inside a word reaches the shell as a pipe. The shell runs the text after it as a command, which does not exist.
`swift test --filter` takes a regular expression, so `A|B` is a natural thing to try.

## Repro

1. Run `make test-package-select PACKAGE_TESTS='OpenWithTests|RoutedOpenerTests'`.
   Expected: both classes run, or the target refuses the value and says to separate names with spaces. Actual: exit
   127 after the build.

## Fix

Either works, and they differ only in what a pipe means:

- Refuse a value that holds a shell metacharacter, with a message that says to separate names with spaces.
- Quote each word, so a filter such as `A|B` reaches `swift test` as one regular expression.

`make test-app-select` takes its names the same way and is worth the same look.

Found on 2026-12-11, during UTERM-073 M2.

## Triage notes

Checked on 2026-12-12. The 2026-12-11 run confirmed the exit 127. `make -n test-package-select PACKAGE_TESTS='A|B'`
now prints `swift test ... --filter A|B` with the pipe bare, so the shell splits the line there.

Choose quoting over refusing. The Makefile's variable comment says "swift test filters". README.md line 92 says the same.
`swift test --filter` takes a regular expression, so `A|B` is a valid filter. A refusal would drop regex filters. The
same bare word also lets the shell expand `*`, `?`, and `[`, and run `$(...)` or a backtick in a name. Quoting fixes
all of those. Refusing fixes only the characters it lists.

The fix must also survive a single quote in a name. Escape it with `$(subst ','\'',$(t))` or pass the list another way.

`test-app-select` is not broken the same way. It passes `"$(UI_TESTS)"` in double quotes to
`scripts/run-ui-test-selection.sh`, which splits on spaces. A pipe there is data. It builds a bad `-only-testing` name,
and the run fails with "no tests ran". `$`, backtick, and `"` in `UI_TESTS` would still break the quoting. That is a
separate and lesser case. `fmt-select` filters its names by suffix and takes paths, so a pipe is not a regex there.

No test covers a select target. `scripts/test-ci.sh`, which `make test-ci` runs, holds Makefile fixtures already, such
as `derived_data_paths` near line 450. The regression test belongs there. Run
`make -o ghostty test-package-select PACKAGE_TESTS='A|B'` with a fake `swift` first on `PATH`. Assert that the fake got
`--filter` and `A|B` as separate arguments, and that the run exited 0.
