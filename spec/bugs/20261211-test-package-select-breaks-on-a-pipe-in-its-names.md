# `make test-package-select` breaks when its names hold a pipe

**Status:** fixed 2026-12-13
**Fixed:** 2026-12-13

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

## Sweep critique (2026-12-12)

The sweep's critic checked the triage notes against the Makefile and GNU Make 3.81. It agreed on quoting and on the
size. It found one decision the notes left out, so the sweep wrote no fix.

The open decision is what a `$` in a name means. Make expands `$(PACKAGE_TESTS)` before the shell sees it, at the
guard on line 157 and in the recipe on line 159. Checked with `make -n`:

- `PACKAGE_TESTS='Foo$'` prints `--filter Foo`. The end anchor is lost, and the filter matches more tests.
- `PACKAGE_TESTS='^Foo\.bar$ Baz$x'` prints `--filter ^Foo\.barBaz`. Two filters merge into one. Make warns and exits 0.
- `PACKAGE_TESTS='Foo$$'` prints `--filter Foo$`. That is the only way to pass a `$` today.

Quoting cannot fix this. The options:

- Read the names with `$(value PACKAGE_TESTS)` on both lines. A name then reaches `swift test` as typed. A caller who
  types `Foo$$` today would send `Foo$$`, which still matches as an end anchor. No caller in the repo passes a `$`.
  The critic recommends this one.
- Keep make's expansion, and document `$$` in the Makefile's variable comment and in `README.md`.

Corrections to the triage notes:

- Quoting does not stop `$(...)` in a name. Make expands it first, to nothing. Quoting does stop backticks and globs.
- The repo already quotes a regex after `--filter`. `test-package-shard` does it on lines 150 and 153. That is the
  pattern to cite.
- With quotes, the shell stops removing backslashes in a name. `Foo\.bar` reaches swift as `Foo\.bar`, where today it
  arrives as `Foo.bar`. No caller passes a backslash.
- For a single quote in a name, use `$(subst ','\'',$(t))`. It was checked under Make 3.81.

Notes for the regression test in `scripts/test-ci.sh`:

- It fails on the unfixed recipe for the bug's reason. The fake `swift` gets `--filter A`, and `B` exits 127.
- `-o ghostty` skips the Ghostty build, and `scripts/run-swift-tests.sh` finds a fake `swift` on `PATH`.
- The fake must write its arguments to a file named by an environment variable, since its stdout goes into the
  watchdog's pipe. Set `TEST_HANG_DIR` to the scratch folder.
- The script exits early off Darwin, so the fixture runs only in the macOS jobs.
- Add a `Foo$` case if `$(value)` is chosen, and an `it's` case for the quote escape.

Unverified: whether `swift test` exits 0 when a filter matches nothing. If it does, a mangled filter can pass with no
test run.

## Fix (2026-12-13)

Reproduced again before the fix. `make -n` printed a bare `--filter A|B`, and the new fixture failed with
`RoutedOpenerTests: command not found` and exit 127.

The `$` decision resolved toward reading the names unexpanded. A name then reaches the command as typed. Documenting
`$$` would leave the trap in place, and a caller who types `$$` still sends an end anchor.

`Makefile` now reads `PACKAGE_TESTS` and `UI_TESTS` with `$(value ...)`, and quotes them through a `shell_quote` helper
that escapes a single quote. `test-package-select` passes each name as its own quoted `--filter`. `test-app-select`
passes the whole list as one quoted argument, so `"`, `$`, and a backtick no longer break it either.

The regression fixture is in `scripts/test-ci.sh`. A fake `swift` on `PATH` records its arguments. The fixture checks a
pipe, `Foo$`, `^Foo\.bar$`, a single quote, and a backtick. It also checks the `test-app-select` recipe with `make -n`.
`make test-ci` and `make check` pass. A real `make test-package-select PACKAGE_TESTS='OpenWithTests|RoutedOpenerTests'`
ran both classes, 48 tests.

`swift test` was not checked for a filter that matches nothing. That question from the critique stays open, and it
no longer bears on this bug.
