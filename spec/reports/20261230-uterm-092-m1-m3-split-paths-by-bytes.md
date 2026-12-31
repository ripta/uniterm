# UTERM-092 M1 to M3: Split Paths by Bytes

<!-- session-report owner: 2bd2b1de-5607-4e2b-8587-27f137ccbeeb -->

Work-queue run with two rows, started on 2026-12-30. UTERM-092 makes every place that reads a string as a file path
split it on the slash byte. Today many places split by Swift characters, so a name that starts with a combining mark
hides the slash before it. This report carries the run state. The row is built, and it closes the two holes that were
run in the VM: the open under a marked folder in a protected place, and the lookup across a mount.

## Status

| Milestone | Run status |
|---|---|
| UTERM-092 M1 | DONE |
| UTERM-092 M2 | DONE |
| UTERM-092 M3 | DONE |
| UTERM-088 M1 | DONE |
| UTERM-088 M2 | DONE |
| UTERM-088 M3 | DONE |

The run is finished, and its final review is recorded in the UTERM-088 row's report. No row is held or blocked. The run is serial, in the main checkout on `develop`, with no row branch or worktree. Both
rows change `Packages/UnitermKit/Package.swift` and the `Makefile`, so they are not paired. The run and the UTERM-092
row start from the snip marker that follows "Schedule the byte path split first in the queue". The specs live in this
repo, so the code commits are the specs commits. The UTERM-088 row's report is
`20261230-uterm-088-m1-m3-ci-test-selection.md`.

`make ci-waiting-evidence` ran once while the run was planned, on 2026-12-30:

- The remapped shortcut test had no new failure, so UTERM-060 M5 still waits.
- The first-try measurement fired, at 61 of 50 pull request runs since 2026-12-21T05:44:40Z. The run makes that
  measurement between its two rows.
- GitHub would not serve the logs of 190 app jobs, so those were not judged.

## How checks run

The machine has no Xcode, only the command line tools. Package tests, UI tests, `make fmt-check`, and
`make test-helper-sandbox` run in the Tart VM through `make`. Host `make` runs with Homebrew's bash first on `PATH`:
`env PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin make <target>`. The project's Test Scope rule in `CLAUDE.md`
sets each milestone's scope.

## Best guesses made in the plan

Each one is the plan's, approved with it.

1. The check script scans `Sources/`, `App/`, and `Helpers/`, and leaves tests out. It rests on "Whether a check keeps
   new sites out", which names code. If wrong, the script also scans tests, and each test's form needs an exemption.
2. The script matches `$0 == "/"` for the closure form, and its header says a named character test is out of its sight.
   It rests on the same decision. If wrong, a closure with a named argument that compares with a slash goes uncaught.
3. `App/BrowserTestHook.swift` tests a process path by its suffix, and is converted. The proposal counts three hooks,
   and this is a fourth site. If wrong, the site takes an exemption.
4. M1 converts all of `ScriptInputFile` except its `/dev/` test, which stays in M3. M1's check asks for the parent
   folder "as written and as resolved", and both go through code that M3 had listed.
5. Three empty-list guards are added where `PathComparison.isInside` replaces a text prefix. The policy reader refuses
   a link recorded as `/`, `LinkedFolders` keeps its strict test, and `ProtectedLocations.adding` keeps no entry for a
   resolved `/`. Each keeps the behavior before the change.
6. `TargetLocks` keeps its own cut before the last name if the helper's forms do not fit it, and calls the helper for
   the split.

## Milestones

### UTERM-092 M1: the helper, and the checks that guard files

Commits, by subject: "Split paths at the slash byte in the checks that guard files", and before it "File two name
tests that a mark or U+0600 defeats".

**What it built.** A `PathNames` target with no dependencies splits a path on the slash byte.
`PathComparison.plainComponents`, `ProtectedLocations`, `ScopedOpen`, `ScopedLookupOpen`, `ConfinedFile`, the exec
package's start folder, `HostLaunchScope`, the policy file's reader, `LinkedFolders`, the script input file, and
`HelperImageFolderLookup` read paths through it. `LinkWalk` needed no edit, and a new test pins its changed behavior.

**Scope and checks.** The scope was the plan's, under the project's Test Scope rule. The changed files matched the
plan's list, so nothing widened. The default heuristic's reach check did not run, since the project's rule sets the
scope. Every check passed:

| Check | Where | Result |
|---|---|---|
| `make check` | host | exit 0 |
| `make test-ci` | host | exit 0 |
| `fmt-check` and `lint`, through `scripts/run-ui-tests-in-vm.sh` | VM | exit 0, after a first run that found two long lines and doubled blank lines in the new code |
| `test-package`, through `scripts/run-ui-tests-in-vm.sh` | VM | 9383 tests, 50 skipped, 0 failures, and the log store tests passed |
| `make test-app-select` for `ControllerConsentUITests`, `ExecPaneUITests`, `ScriptRunUITests`, `PendingRequestsUITests`, `TextViewerUITests`, `ImageViewerUITests`, `ReplCapabilityUITests` | VM | 94 tests, 0 failures |
| `proposals.py check` | host | no finding on UTERM-092 |

Test cost was not measured. The Makefile has no `test-cost` target.

**Crash reports.** The package run left 12 reports in the VM, from `DocumentDecoderHelper`, `ImageDecoderHelper`, and
`ListConverterHelper`. The ones the run's summary expanded abort in `FaultInjection.perform`, which tests cause on
purpose. None names uniterm. No `ExcUserFault_xctest` report appeared in the VM or on the host. The UI run left no
crash report, and printed "The UI run opened no session outside the build, in 103 endpoint request(s)."

**Red before green.** The new tests ran in the VM on the unfixed source: 185 tests, with 45 failed assertions. Every
marked-name test failed there for the bug's reason. The tests of both spellings, and of a link recorded as `/`, passed
before and after. `PathNamesTests` could not run on the unfixed source, since the target was new.

One test needed a second proof. On the unfixed source,
`ExecPackageDriverTests.testAStartFolderWithAHiddenDotDotIsNamedByWhereItLeads` ended before its assertion. With only
`ExecPackageRun.plain` reverted, it failed at the `startFolder` assertion, 117 bytes against 110. The 7 extra bytes are
`sub/../`. So the test pins `plain`. On the fully unfixed source the launch failed closed: the link walk took
`../<mark>trip` as one name, and `LookupPool` refused the path with `EINVAL`.

**Best guesses.** The plan's guesses 4 and 5 were built as written. One more was made:

- The helper has a `holdsSlash` form, for the image lookup's test of a name with a slash. Nothing in the proposal names
  the helper's forms. If it is wrong, that site tests the bytes itself, and M3's check script must allow it.

**Review.** The reviewer reported no findings, and `adr-impact` reported no conflict, deviation, or supersession.

- Note, fixed by proof: the exec package test above. It is settled, as "Red before green" says.
- Note, filed: a Photos library whose name ends in U+0600 is not treated as a protected place. See Bugs.
- ADR candidate, recorded as `Undecided` in the proposal's Decision Log: a check on a path judges the same names the
  kernel will act on. No ADR states it. ADR-19 is about a name that is lost or replaced, not about where a name ends.

**Bugs found.**

- Filed: `spec/bugs/20261230-a-mark-after-the-dot-lists-a-dot-file-as-a-deck-image.md`. A host probe and a code trace
  confirm the string behavior. The listing was not run end to end.
- Filed: `spec/bugs/20261230-a-photos-library-whose-name-ends-in-u0600-is-not-protected.md`. Confirmed the same way.
- Not filed: `ProtectedLocations(home: "/")` protects nothing. The home comes only from `NSHomeDirectory()`, which
  ignores `HOME`. It is `/` only when `CFFIXED_USER_HOME=/` is set on purpose, or for an account whose home is `/`.
  `dscl` lists no such account on this Mac. So nobody reaches it in normal use.

**Left for the user.** Edits the run found and did not make:

- `proposals.py freeze` reports changes to nine implemented proposals, all with origin `other`: UTERM-003, 017, 037,
  042, 058, 062, 071, 072, and 075.
- `proposals.py check` reports eight unanswered pending overrides, in UTERM-048, 049, 052, 053, 080, and three in
  UTERM-087.

### UTERM-092 M2: packages

Commits, by subject: "Read packaged paths and load paths at the slash byte", and before it "File the rpath spellings
that load an unchecked packaged library".

**What it built.** `ControllerPackage` depends on `PathNames`. `isSkipName`, `checkPath`, and the splits in `readFiles`
use it. `PackageFiles.openFile` and `SnapshotWriter.begin` split with it, and refuse a path that holds no name where
they ended the process before. `MachOLoadCheck` reads every load path by its bytes, through a private `rest(of:after:)`
that replaces each prefix test and its `dropFirst(count)`.

**What it changes for a package.** A packaged path is ASCII, so only `MachOLoadCheck` meets the change in production.

- Refused now, accepted before: `@loader_path/../../<mark>x` and `@executable_path/../../<mark>x`, which leave the
  package, and `/usr/lib/../<mark>x` and `/System/Library/../<mark>x`. The tests build the load commands. No library
  was loaded through any of them.
- Accepted now, refused before: a search path `@loader_path/<mark>x` or `@executable_path/<mark>x`, a library
  `@rpath/<mark>x`, and a path under `/usr/lib/<mark>x` or `/System/Library/<mark>x`. Each is inside the package or a
  system folder as the kernel reads it. The plan named only the first. The reviewer and `adr-impact` each traced that
  none widens what a package may load, and that none can increase an existing approval.
- A skip name with a slash beside a mark is refused when a descriptor is read.

**Scope and checks.** The scope was the plan's. The changed files matched the plan's list, so nothing widened. Every
check passed:

| Check | Where | Result |
|---|---|---|
| `make check` | host | exit 0 |
| `make test-ci` | host | exit 0 |
| `fmt-check` and `lint` | VM | exit 0, after a first run that found one long line, and again after the review fixes |
| `test-package-select` for `PathNamesTests`, `ControllerPackageTests`, `ControllerTrustTests`, `ExecPackageDriverTests` | VM | 279 tests, 0 failures |
| `test-package-select` for `ControllerPackageTests`, after the review fixes | VM | 115 tests, 0 failures |
| `make test-app-select` for `ControllerRunUITests`, `ControllerConsentUITests`, `ExecPaneUITests` | VM | 25 tests, 0 failures |
| `proposals.py check` | host | no finding on UTERM-092 |

**Crash reports.** The VM runs left no crash report. The UI run printed "The UI run opened no session outside the
build, in 26 endpoint request(s)." The host has three `xctest` abort reports, `xctest-2026-12-30-053200.ips`,
`-053208.ips`, and `-053216.ips`, from the time of `make test-ci`. Its watchdog fixtures abort copies of `sleep` and
`bash` named `xctest`. Two were read: each is a temp-folder `xctest` with no `XCTAutomationSupport` among its images.
They do not count. No `ExcUserFault_xctest` report appeared.

**Red before green.** `ControllerPackageTests` ran in the VM on the unfixed source: 114 tests, 21 failures, each for the
bug's reason. `name.contains("/")` does miss a slash beside a mark, which the plan had only traced. One test,
`testASnapshotMakesTheFolderBeforeAMarkedName`, first showed an unclear `NSCocoaErrorDomain 260`. Run again with `begin`
wrapped, it threw "cannot write the snapshot's d/<mark>f: No such file or directory", the bug's reason. The Cocoa
error is not explained, and does not occur on the fixed code. The two empty-path tests were added after that run, since
the old code traps on them. They pin the fix, not a failure that was seen.

**Best guesses.** The lookahead plan's eight, as built:

1. An empty path throws `.contents` from `openFile` and `.io` from `begin`, as each method's other throws do.
2. `.` and `..` stay names in `openFile` and `begin`. `checkPath` is the guard.
3. `MachOLoadCheck` compares whole names with `String` equality and no case folding. `/usr/LIB/x` stays non-system.
4. A marked name inside the package or a system folder is accepted in a load path. If wrong, the check refuses any
   load path with a marked name, which the proposal does not ask for.
5. The writer tests live in `PackageSourceTests`.
6. Resolved load paths stay strings. If wrong, an enum of system and packaged paths replaces the `@package/` marker.
7. Settled by the run on the unfixed source.
8. The `PackageFiles` and `SnapshotWriter` tests show the rule. No hole a package could use was closed there.

**Deviation.** The proposal's third M2 check was amended, with its marker and a Decision Log entry that quotes the old
text. It now says a marked name inside the package or a system folder is read as any other name.

**Review.** No correctness or security finding. Four findings, all fixed: the amendment lacked its marker and its old
text; `testAMarkedLibraryThePackageDoesNotHoldIsRefused` asserted a message the old code also gave, and now asserts
"which the package does not hold", confirmed by reading and not by a run on the old file; a test that duplicated the
`unicode-alias` fixture was dropped; and a doc comment had moved to the wrong constant. One note was applied: the As
built block now names the system-folder paths the old check accepted. `adr-impact` reported no conflict and no new
candidate.

**Bugs found.**

- Filed: `spec/bugs/20261230-an-rpath-spelling-the-check-misses-loads-an-unchecked-packaged-library.md`. It predates
  this row. A probe built real binaries, ran the real `MachOLoadCheck`, and loaded through dyld on macOS 27.0. With
  search paths `/usr/lib/swift` and `@loader_path/../lib`, `@rpath/sub//lib.dylib` and `@rpath/Sub/lib.dylib` each
  passed the check, and dyld loaded the packaged copy and then a library outside the package. `@rpath/sub/lib.dylib`
  was refused. A run through `uniterm controller run` was traced only. The fix needs two design calls, so it is not
  fixed here.
- Not filed: the old candidate filter cut nine characters off any candidate, a path on disk included. No input turns
  that into a listed file, and the rewrite removes it.

### UTERM-092 M3: the remaining sites, and the check script

Commit, by subject: "Read every remaining path at the slash byte, and check for new sites".

**What it built.** Every site in the proposal's M3 list reads a path through `PathNames`. So do the six sites that
already split by bytes, `App/BrowserTestHook.swift`, and the file explorer's description. The App target links
`PathNames`, and 14 package targets gained the dependency. `scripts/check-path-names.sh` fails when Swift code under
`Sources/`, `App/`, or `Helpers/` splits or tests text at a slash by characters. `make check` runs its self-test and
then the check. No new `PathNames` form was added.

**What it changes.**

- A path whose first name starts with a mark is read as absolute, where it was read as relative or refused.
- A name with a slash hidden by a mark is refused where a bare name is required. That includes the image viewer's
  saved `current` name. No build writes such a name, so no version moves, per `docs/saved-state.md`.
- `//dev/null` counts as under `/dev`. The old text test missed it, for a reason that is not a mark.
- A driver's path of `/<mark>x` resolves to that path. It resolved under the driver's start folder before.

**Scope and checks.** The scope was the plan's. The changed files matched the plan's list, apart from
`FileExplorerDescription.swift`, which the review added. Its tests and `FileExplorerUITests` ran for it. Every check
passed:

| Check | Where | Result |
|---|---|---|
| `make check`, with the new script | host | exit 0, again after the review fixes |
| `make test-ci` | host | exit 0, before the review fixes, which changed no file it reads |
| `/bin/bash scripts/check-path-names.sh --self-test`, then the check, under bash 3.2 | host | both pass, again after the review fixes |
| `fmt-check` and `lint` | VM | exit 0, after one import-order error was fixed, and again after the review fixes |
| `test-package` | VM | 9416 tests, 50 skipped, 0 failures, and the log store tests passed |
| `make test-app-select` for the plan's 13 classes | VM | 170 tests, 0 failures |
| `test-package-select` for `FileExplorerAppletTests`, after the review fixes | VM | 209 tests, 4 skipped, 0 failures |
| `make test-app-select` for `FileExplorerUITests`, after the review fixes | VM | 13 tests, 0 failures |
| `proposals.py check` | host | only the two findings that the row's finish clears |

The full package tests and the other 12 UI classes were not run again after the review fixes. The only Swift change
since those runs is one line and one import in `FileExplorerDescription.swift`.

**Crash reports.** The package run left 12 reports in the VM, from `ImageDecoderHelper`, `DocumentDecoderHelper`, and
`ListConverterHelper`. Each holds `FaultInjection`, which tests cause on purpose. One is stamped 09:55 and the rest
14:1x. That is taken for VM clock drift, and was not checked. No `ExcUserFault_xctest` report appeared, and the host
gained no report. The UI runs left none, and printed "The UI run opened no session outside the build, in 189 endpoint
request(s)." and, for the second run, "in 15 endpoint request(s)."

**Red before green.** The new tests ran in the VM on the unfixed package source. Each fails there for the bug's
reason, after three fixture corrections: three viewer-description tests crashed on a duplicate dictionary key, the
image viewer test lacked a required key, and `testANameWithAHiddenSlashIsRefused` had passed for another reason and now
expects "missing". No new test passes both before and after. Four kinds of site have no failing test: the bundle-path
split in `ScriptCommandLocation`, which changes no reachable result; the sites that already split by bytes; the App
hooks, which are debug-only; and the `MachOLoadCheck` rewrite.

**The check script.** It has 58 exemptions, for 60 hits. 38 are for strings that are not paths, such as cookie paths,
MIME types, workbook part names, and block-list rules. 20 are for real paths that nothing splits or tests by
characters: lists of whole folders that `PathNames` splits or that are compared whole, two search paths handed on
whole, a fallback shell, and three probe paths opened whole. The header says what the scan cannot see: a `case "/"`, a
`where` clause, a comparison outside a closure, a prefix that a function returns or another file declares, a bound
literal whose only slash is in its middle, `append("/")`, NSString and URL path calls, C sources, and tests.

**Best guesses.**

1. The script scans Swift under `Sources/`, `App/`, and `Helpers/`, and leaves tests and C out.
2. One exemption is a file, a needle, a count, and a reason. A list element is exempted alone.
3. The method forms flag any literal that holds a slash, not only one at its edge. The decision names those forms
   "with a slash literal". This added 5 exemptions.
4. A real path constant takes an exemption whose reason says its expression reads no path by characters. The decision
   gives a cookie path as its example of a reason, and does not limit the reasons.
5. `TargetLocks` keeps its own cut before the last name, by a byte offset, and calls the helper for the split.
6. The viewer-refresh check is met by a `FileWatcher` test. Both viewers watch through it.
7. A driver's `/<mark>x` now resolving to itself corrects a misreading under ADR-13, and does not reinterpret an older
   program's message. `docs/scripting.md` promises only that a relative directory means a place under the start
   folder. ADR-13 has no carve-out for a bug fix, so this rests on reading "old meaning" as the wire's documented
   meaning. Both wires are at version 0. If it is wrong, the old reading comes back for that one path.
8. The byte tests on wire data and lookup fields stay as they are. NSString and URL path calls are outside the
   proposal. A probe on the host shows they cut at the slash and keep a mark with its name.

The plan's guess that the script matches only `$0 == "/"` was withdrawn in review. The script now catches a closure's
named argument too, as the user's decision is written.

**Deviations.** Three milestone texts were amended, each with its marker and a Decision Log entry that quotes the old
text: "the three test hooks" is "the test hooks"; M3's last check, and the mitigation of "A site is missed", say an
exemption gives the reason "its expression reads no path by characters". No decision changed, and no pending override
was needed.

**Review.** No defect in the converted sites or the project entries. Three findings, all on the script, all fixed: a
closure with a named argument passed; `path.last! == "/"` passed though the header said it was flagged; and the
narrower reading of two forms in the user's decision was recorded only in As built. The script was widened to catch
those forms, so the decision's text stands. Five notes were applied: exemption needles no longer match after an
identifier or a dot, list elements are exempted one at a time, `.init("/")` and `appending("/")` are caught, an empty
scanned folder no longer prints a warning, and the file explorer's description calls the helper. `adr-impact` reported
no conflict and no new candidate.

**Bugs found.** None in this milestone.

### Row review of UTERM-092 M1 to M3

Commits, by subject: "Call the path helper from the two scripting guards that tested a first byte", then "Mark the
byte path split implemented, and close its bug".

The reviewer read the whole range and found no correctness or security defect. It searched the check script's blind
spots and found no path site still split or tested at a slash by characters. It did not search C sources, and ran no
package or UI tests. `adr-impact` read the three milestones together and reported no conflict, deviation, or
supersession.

**Findings, both fixed.**

- Two guards in `WindowScripting.swift`, in `openFile(path:)` and `checkDirectory`, tested a path's first byte
  themselves. They call `PathNames.isAbsolute` now. No input changes its result, so no test was added.
- The bug file and its index row still said `proposed`. The reviewer checked each item of the bug's Cause, Triage, and
  Critique sections against the tree, and the row fixes it in full. The row's finish closes it as fixed.

**Notes applied.**

- The script's header names one more blind spot: a test through an exempted constant, even in the same file.
- The reading of ADR-13 behind best guess 7 of M3 is in the proposal's Decision Log, and M3's As built block points to
  it.

**Checks for the fixes.** Their scope came from their own diff: one Swift file in `WindowKit`, the script's header, and
the proposal. Every check passed.

| Check | Where | Result |
|---|---|---|
| `make check` | host | exit 0 |
| `/bin/bash scripts/check-path-names.sh --self-test`, then the check | host | both pass |
| `fmt-check` and `lint` | VM | exit 0 |
| `test-package-select` for the ten `WindowKitTests` classes that test the two guards | VM | 136 tests, 0 failures |
| `make test-app-select` for `ScriptOpenUITests` and `ScriptRunUITests` | VM | 12 tests, 0 failures |
| `proposals.py check` | host | only the two findings that the row's finish clears |

The ten classes are `ScriptFileOpenTests`, `ScriptTabFileOpenTests`, `ScriptBrowserTabFileOpenTests`,
`ScriptOpenQuestionTests`, `FolderRoutingTests`, `ProgramCallSweepTests`, `WindowScriptingTests`,
`ScriptUncheckedDirectoryTests`, `PaneControlTests`, and `FileExplorerWindowTests`. No UI class drives
`checkDirectory`, since no script under `UITests/` passes a directory, so the package tests alone cover that guard. The
UI run printed "The UI run opened no session outside the build, in 12 endpoint request(s)." No run left a crash report.

**The row's finish.** UTERM-092 is `implemented`, its queue row is at the end of `history.md`, and the bug
`20261224-a-name-that-starts-with-a-combining-mark-hides-a-slash-from-path-checks` is `fixed`.

## Open after this row

- Three bugs are filed and open: the `@rpath` spellings that load an unchecked packaged library, which needs two design
  calls; a dot file with a mark after its dot that a deck lists; and a Photos library whose name ends in U+0600.
- One ADR candidate is `Undecided` in the proposal's Decision Log: a check on a path judges the same names the kernel
  will act on.
- NSString and URL path calls are outside the proposal. 63 files under `Sources/` and `App/` use them. Two probes on
  the host show they cut at the slash and keep a mark with its name.

## Status of this report

The UTERM-092 row is finished. UTERM-088 is not started.
