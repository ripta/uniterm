# UTERM-034 M1: the command reads a declared file

Second row of the `/work-queue next 6` run that began 2026-12-01. The run state and the plan's best guesses are in
[the first row's report](20261201-uterm-032-m1-m2-run-time-input-file.md). Every commit is in this repo, on
`agent/petunia`.

This row's base is "Mark UTERM-032 implemented and move its row to history".

## UTERM-034 M1: the command reads a declared file

Commit: "Stream a declared script's bytes from the command to the app".

The command reads a declared file once with the invoker's access. It sends a begin with the name, the byte count, the
signature bytes, and the resolved path as the program's claim. Then it sends the bytes as chunks, and the declaration
last. The app authenticates the peer before it reads any chunk. It hashes the bytes as they arrive, verifies the
signature over them, and writes nothing under the runs root. Helper tag 11 and app tag 10 are retired by name.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass.
- `make fuzz` passed in 375 s, before the review fixes. The fixes changed no wire layout.
- The full `caffeinate -dimsu make test-package` passed in 711 s before the review fixes, and in 712 s after them.
- The UI test bundle builds.
- `proposals.py freeze` shows no disallowed hunk in UTERM-032 or UTERM-034.

### UI suite owed

The full `make test-app` started at 18:01 UTC hit a locked screen. Every test failed with "Failed to activate
application (current state: Running Background)", and the run was cancelled after 28 minutes. A locked screen is not a
reason to block a row under the run's rules. The milestone commits once its other checks pass, and its UI suite is
owed. The run reruns every owed UI suite as soon as a short probe shows the screen usable, and before the final
review. A failure there gets a fix commit of its own.

A probe at 18:42 UTC, `make test-app-select UI_TESTS='ScriptRunUITests'`, failed the same way. The screen was still
locked, so this milestone's UI suite is owed.

### Best guesses from the implementer

These are in UTERM-034's Decision Log as run best guesses.

1. The begin carries the resolved path as the program's claim. It groups the versions of a file with no ID, and it
   gives the review its Path line. The app never opens it. The plan listed only the name, the count, and the
   signature.
2. A presence flag on the signature means an empty `.sig` is refused, not read as unsigned. A count of 0 is refused.
3. The command parses the declaration, reads the input file, and reads the `.sig` before it connects.
4. A signed file is held whole in memory while it is verified, up to the 32 MiB cap. An unsigned file is hashed as it
   arrives and kept nowhere.
5. Each send has a stall limit, 30 s by default, which is longer than the app's 5 s deadline.

### Review findings

- Fixed: blocking writes did not meet "never blocks writing into a socket the app has stopped reading". The command
  now bounds each write with `SO_SNDTIMEO`. A stall reports the app's refusal text, or "uniterm stopped reading the
  script file". A new test uses a fake app that neither reads nor closes.
- Fixed: the parent-folder swap test could not fail on the old code, because it swapped after review. A protocol
  test now sends a begin whose claimed path runs through a link to a decoy. It asserts that the version is the hash of
  the bytes sent. That test was not run against the old code.
- Fixed: the begin's signature bound and the reader's cap were two constants. They are now one constant.
- Fixed: one line of about 175 columns in the proposal.
- The reviewer judged two points. The chunk messages can carry a package without a second mechanism, but only the
  one-file case is built and tested. The path claim in the begin is acceptable.
- `adr-impact` found no conflict. A candidate ADR for the byte-stream pattern can wait for UTERM-057.

### Amendments and bugs

- UTERM-032 is implemented, so it took "Superseded in part by UTERM-034" markers on "Which argument is the input
  file", "How the text reaches the script", and M1's status, with a Decision Log entry.
- UTERM-021 already had its markers.
- `spec/bugs/20261116-script-snapshot-reads-program-chosen-path.md` is closed as fixed. It was traced, never
  reproduced.

### Left to the user

On a Mac where uniterm holds a Documents grant, run a declared file in Documents from a program started outside
uniterm. The read must be refused, or the privacy prompt must name the launching program, not uniterm.

## Row review: UTERM-034 M1

The holistic review found no correctness or security defects. `adr-impact` found no conflicts across the range.

Fixed, in "Size the declared file deadline to the bytes it carries":

- The one deadline started before the peer check and covered the whole transfer, yet stayed at 5 s. It is now 5 s plus
  0.5 s per announced MiB: 21 s at the 32 MiB cap, and 69 s for 128 MiB. The rule takes a total byte count, so
  UTERM-057 can pass a package's sum. The command's 30 s stall limit stays above the largest file's deadline, and a
  test pins that. The 2 MiB/s floor is an unmeasured run best guess.
- The `readScript` wrapper only forwarded to `readSource`, so it is gone.

Carried to UTERM-057 M1's brief, not acted on here:

- The chunk message fits a package, but the listener's `readFileBytes` and its one-shot chunk gate are written for one
  file. UTERM-057 must generalize them, with staged gates, per-file digests, and a disk sink, rather than add a second
  mechanism.
- UTERM-057's text still says neither proposal has built the chunk messages. Its Dependencies line and its Risks
  entry need updating.

Checks: `make fmt-check`, `make lint`, `make check`, `proposals.py check`, 89 selected package tests, and the full
`caffeinate -dimsu make test-package` all pass. The screen was locked, so no UI test ran. This row's UI suite stays
owed.

## Owed UI suite: paid

At 19:05 UTC, a probe run of one `ScriptRunUITests` case passed. The screen was usable again. The full
`caffeinate -dimsu make test-app` then ran on "Mark UTERM-034 implemented and move its row to history" and passed: 289
tests, 0 failures, 1856 s. That covers this row's milestone and its row-review fix. UTERM-057 M1's implementer was already
working in the same tree. If any of its early edits were present when the build ran, they were built in too. The run
did not check.
