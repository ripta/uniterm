# UTERM-085 M1 to M6: A Terminal Shows Each Command's Result, and Jumps and Copies by Command

<!-- session-report owner: 365626a9-8dfc-475f-a7ba-3063d7cf156d -->

Work-queue run started 2026-12-22, one row. This report carries the run state. UTERM-085 gives each shell command in a
terminal's scrollback a stripe with its result, two commands that jump between prompts, and two that copy a command's
line or its output. It rests on a new patch to the pinned Ghostty, the library that emulates the terminal.

## Status

| Milestone | Run status |
|---|---|
| UTERM-085 M1 | DONE |
| UTERM-085 M2 | QUEUED |
| UTERM-085 M3 | QUEUED |
| UTERM-085 M4 | QUEUED |
| UTERM-085 M5 | QUEUED |
| UTERM-085 M6 | QUEUED |

**Paused after M1, at the user's request on 2026-12-22.** M1 is reviewed and committed. M2 does not
start until the user says to resume. The plan's approval still covers M2 to M6.

The row has no dependency. No row is held or blocked. The run and the row start from "Settle data safety, staged copies,
the waiting close, and the catalog rule", a commit of another session on the same branch. The specs live in this repo,
so the code commits are the specs commits.

`make ci-waiting-evidence` ran once at the start. Nothing it watches had fired.

## The user's answers

Given on 2026-12-22, from mockups, and recorded in the proposal as the user's decisions:

- The stripe is green, red, or gray, beside all of a command's rows. A failed stripe is wider.
- A duration shows from 2 seconds. A running command has a static blue stripe and no text.
- The jump's target is an accent arrowhead in the gutter. The context menu holds the two copies only.
- fish and elvish are added to the UI test VM and to CI's package jobs.

## Best guesses from the plan

1. A blank row that a reflow writes late takes the number of the row written before it. The proposal's change to
   `copyRowMetadata` alone loses that number, and M1 requires it.
2. fish and elvish mark no start of the typed text. M1 found that both, and zsh, can send the command line on their
   start mark, which Ghostty already parses. So Copy Command Line can work in elvish too.
3. Numbering stops after 4,194,302 commands in one tab. No number is reused. The plan said 8,388,607, but M1 needed one
   of the 23 free bits to mark rows after a command's end.
4. The token is per session, and set only once shell integration is set up. Program tabs and `/bin/bash` never get it.
   The proposal names patch 008's base environment, which is one value for the whole engine.
5. The change check also covers wheel scroll, scroll to bottom on a key press, search, clear, and reset. They bypass the
   three places the proposal lists.
6. "Last failed command" keeps today's meaning: the last command's code, if it failed. The next success clears it.
7. Cmd-Up and Cmd-Down in the open palette stay with its search field.
8. A remapped jump key follows the default key's rule, and reaches the program on the alternate screen.
9. A held key posts an unavailable command's reason once, not on every repeat.
10. A right-click in a program that reports the mouse goes to the program. Control-click stays a left press.
11. The REPL gets no gutter, stripes, or menu, though it uses the same terminal session type.
12. The proposal's Impacts gain UTERM-013's key rule and UTERM-061's palette row rule, which M3 narrows.

## Check scope

The project's own rule in `CLAUDE.md` "Test Scope" picks the UI classes, so no milestone runs the full UI suite. The
project has no suite map, so every milestone that changes product code runs the full package suite. This Mac has no
Xcode, so builds and tests run in the `uniterm-ui` VM.

## M1: the patch reports where commands are

### What landed

One commit, "Report each shell command's place and result from Ghostty". Patches 011 to 013 number each command's rows,
answer queries about them, and pass a per-session token to the shell scripts. The Swift session type exposes the query,
the read, and one change event. fish and elvish are in the UI test VM and CI's package jobs.

### Checks

All ran on the final files. Builds and tests ran in the VM.

| Check | Result |
|---|---|
| `make fmt-check`, `lint`, `check`, `test-ci` | Pass |
| `make test-package` | 7,944 tests, 0 failures, 45 skipped |
| `make test-helper-sandbox` | 17 tests, 0 failures |
| `make ghostty-offline-check` | Pass |
| `make test-ghostty-patches` | 33 tests, pass, about 2 minutes |
| `TerminalUITests`, `PaneCommandUITests`, `WindowSlotUITests` | 18 tests, 0 failures |
| `PaneInspectorUITests`, `WindowsUITests`, `TabsUITests` | 41 tests, 0 failures |

- **Widened from the plan:** `make test-ghostty-patches` is new. The change also reached `Makefile`, `README.md`,
  `scripts/build-ghostty.sh`, `scripts/ghostty-proof-key.sh`, and `scripts/test-ci.sh`, which the plan did not list.
- **Reach check:** it found a reach into security, through the token. The project's "Test Scope" rule keeps the full UI
  suite out, so the run added the last three UI classes, whose tests read what the patches change.
- **UI runs:** none opened a session outside the build, and none left a crash report.
- **Crash reports:** the package run's five are helpers that `FaultInjection.perform` ends on purpose. The `xctest`
  reports on this Mac are the stand-in process that `make test-ci` aborts.
- **Not proven:** the new CI step has not run on a GitHub runner.
- **Test cost:** `TerminalCommandTests` has 19 tests and takes about 46 seconds.
- **An early failure:** `testEachChangeIsReported` failed in the first full package run. The test reset its counter
  after the report it waited for had already come. It was reproduced, and now ends the command on a key press.

### Review findings

The first review and the implementer's own traces gave ten items, and a second review gave three.

| Finding | Disposition |
|---|---|
| The change check missed a one-row scroll that takes a prompt out of view | Fixed |
| Nothing reported the alternate screen coming up or going | Fixed, one event each way |
| A command that wrote over older rows was taken to start there | Fixed |
| A command trimmed from scrollback claimed its first row was in view | Fixed |
| The proposal did not say the table holds the command line | Amended |
| Nothing ran the patches' own Zig tests | Fixed, with a make target and a CI step |
| The reflow test proved nothing on its own | Fixed. The behavior itself already worked |
| An unused `changeLost` value | Removed |
| The token reaches programs that run before Ghostty's script | Amended, with a test that pins two cases |
| bash with `promptvars` off recorded no commands | Fixed |
| A command on screen could read as gone, past a page boundary | Fixed |
| A reflow that keeps the same rows sent no event | Fixed. The Swift test failed only once the reflow bug below was fixed |
| bash with `promptvars` off passed the token on in an exported prompt | Fixed. The export of `PS1` is lost in that setup |

The coordinator read the diff of the last three fixes and of the reflow fix. No reviewer agent has seen them. The row
review covers them.

The ADR check found no conflict, no deviation, and no decision that earns an ADR. It noted that `maxRows` does not bound
all of a read, which M4 should weigh.

### Bugs found

- Ghostty's reflow lost the start of a prompt when a wrapped line's second row moved up. Fixed inside patch 011.
- The pinned bash script printed its hook text with `promptvars` off. Fixed in patch 013.
- **Unowned:** Ghostty's own test `image load: temporary file outside directory prefix is rejected` fails, with one
  leak. It fails the same way without these patches. The cause is not known. The new target leaves it out.

### Best guesses made in M1

Each is in the proposal's Decision Log. These deserve the user's look:

- **Token exposure:** whatever runs before Ghostty's script can see the token, such as a program started from
  `/etc/zshenv` or a fish `conf.d` file. It could write false results into its own tab. Text shown with `cat` cannot.
- **Lost export:** with `promptvars` off, bash's exported `PS1` no longer reaches the programs it starts.
- **Typing:** a letter typed at a prompt sends no event. The end of a started command's first row does.
- **Sleep:** a duration does not count time the Mac slept.

### Measurements

Output speed is the same with and without the patch, within the noise: 0.89 to 0.92 s against 0.90 s for 216 MB of text,
and 0.52 to 0.54 s against 0.53 s for 8 million short lines. A query's median is under 0.1 µs with no marks, 3.7 µs with
one command, and 5.9 µs with 29,015. The last two were 1.7 µs and 3.2 µs before the last fixes. Nobody looked into why.
The slowest query stayed at 22 µs.

### Limits and notes for later milestones

- A very narrow resize after a program wrote over old rows can spread a command past the search's reach.
- A command drawn above older rows can read with old text on its last row until the next prompt is drawn.
- **M2:** place the duration from the text end the event reports. Mouse events that the gutter forwards must send a
  position first.
- **M4:** `readCommand` runs on the main actor today, and `close()` frees the surface there. With starship in bash, a line
  typed after a resize reads back with the prompt's last line in front.

### Left to the user

- How the marks hold up in the user's own prompt theme. starship and powerlevel10k held up in the VM.

### Changes outside the repo

fish and elvish are installed in the `uniterm-ui` VM. The prompt themes used for the record were removed. `pkg`, `probe`,
`zz4`, and `w.patch` in the VM's home folder are of unknown origin and were left alone.

## Edits seen but not made by this run

`proposals.py freeze` lists edits to implemented proposals UTERM-003, 017, 042, 058, 072, and 075, all from outside this
row. `proposals.py check` lists pending overrides the user has not answered on UTERM-048, 049, 052, 053, and 080.
