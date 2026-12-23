# UTERM-085 M1 to M6: A Terminal Shows Each Command's Result, and Jumps and Copies by Command

<!-- session-report owner: 365626a9-8dfc-475f-a7ba-3063d7cf156d -->

Work-queue run started 2026-12-22, one row. This report carries the run state. UTERM-085 gives each shell command in a
terminal's scrollback a stripe with its result, two commands that jump between prompts, and two that copy a command's
line or its output. It rests on a new patch to the pinned Ghostty, the library that emulates the terminal.

## Status

| Milestone | Run status |
|---|---|
| UTERM-085 M1 | DONE |
| UTERM-085 M2 | DONE |
| UTERM-085 M3 | DONE |
| UTERM-085 M4 | DONE |
| UTERM-085 M5 | DONE |
| UTERM-085 M6 | IN PROGRESS |

The run paused after M1 at the user's request on 2026-12-22, and resumed the same day at M2.

The row has no dependency. No row is held or blocked. The run and the row start from "Settle data safety, staged copies,
the waiting close, and the catalog rule", a commit of another session on the same branch. The specs live in this repo,
so the code commits are the specs commits.

`make ci-waiting-evidence` ran once at the start. Nothing it watches had fired.

On 2026-12-23, after M3 and at the user's request, the branch was rebased onto the upstream mainline, and one snip
marker the rebase made redundant was dropped. Nine commits had already landed there and fell out. No commit of this
run changed content. The rebase brought in a CI workflow change and three spec files, and no code, so no test ran
again for it. The run's base is still "Settle data safety, staged copies, the waiting close, and the catalog rule".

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

## M2: stripes and details

### What landed

One commit, "Show each command's result beside its rows in a terminal". Each terminal pane has an 8-point gutter with
a stripe per command, a failed code and a duration after the first row's text, and tooltips and accessibility labels.
The status bar and the pane inspector read the last failed exit code from the command table. The REPL is unchanged.

### Checks

All ran on the final files, in the VM. The scope is the plan's, widened by the reach check below.

| Check | Result |
|---|---|
| `make fmt-check`, `lint`, `check` | Pass |
| `make test-package` | 7,966 tests, 0 failures, 45 skipped |
| `WindowSlotUITests`, `PaneInspectorUITests`, `TerminalUITests`, `TabsUITests`, `ScreenshotReviewUITests`, `TerminalLinkUITests`, `DockedPaletteUITests`, `CommandMarksUITests` | 72 tests, 0 failures, before the last fix |
| `TerminalLinkUITests`, `CommandMarksUITests`, `ScriptRunUITests`, `TerminalUITests` | 27 tests, 0 failures, on the final files |

- **Not run:** the Ghostty patch checks, since no patch or build script changed.
- **Reach check:** it found a reach into security, through link clicks from the gutter, and into access boundaries,
  through a script's captures. The project's "Test Scope" rule keeps the full UI suite out, so the run added
  `ScriptRunUITests`, with 7 tests and 0 failures, and a test for a Command-click in the gutter.
- **UI runs:** none opened a session outside the build, and none left a crash report.
- **Crash reports:** the last package run left 11 helper reports, up from 3. All show `FaultInjection.perform`, which
  ends a helper on purpose. Nobody checked why the count differs.
- **Test cost:** `CommandMarksUITests` has 3 tests and takes about 25 seconds.
- **A wait on the VM:** another session's package run held the VM for about 20 minutes and looked hung. It ended by
  itself. This run did not touch it.

### Review findings

| Finding | Disposition |
|---|---|
| A command that ends while the alternate screen is up left the status bar's code stale | Fixed. The trace confirmed it, and the test failed before the fix |
| A doc comment named a parameter that does not exist | Fixed |
| A file-level doc block bound to no declaration | Removed |
| A UI test slept 4 seconds, and could pass without testing its claim | Fixed. The command now waits for a file |
| "How the patch hands over positions" named one trigger of three | Amended |
| A wheel over the gutter could leave a link preview up | Fixed, with a test that failed first |
| Stripe accessibility frames went stale when stripes moved | Fixed, with a test that failed first |
| The capture test depended on timing | Fixed |
| No test said a tab with no marks has no stripe | Added |
| As built did not say how an exit code of 256 is tested | Added |
| A doc comment left out a config key | Fixed |
| A Command-click in the gutter opened a link whose target was never shown, found by the reach check | Fixed. Presses and drags from the gutter no longer carry Command. The test failed before the fix |

No reviewer agent has seen the fixes. The row review covers them.

The ADR check found no conflict, no deviation, and no decision that earns an ADR.

### Bugs found

- **Open:** closing a terminal tab can hang the app while its program floods it with messages. Filed as
  `bugs/20261222-closing-a-tab-can-hang-the-app-while-a-program-floods-it.md`. The hang reproduced. Its cause is not
  confirmed, and nobody knows yet whether it predates this row. The fix needs a design call in a Ghostty patch.

### Best guesses made in M2

Each is in the proposal's Decision Log.

- A failed command reads `✗ 2 · 48s`, with no duration under 2 seconds.
- A duration shows tenths under 10 seconds and whole seconds from there, cut and not rounded.
- The details start two cells past the row's last text.
- A running stripe's label says how long it has run. A command with no known line is called "Command".
- Stripes sit 1 point from the gutter's left edge, with a 1-point gap between neighbors.
- uniterm now sets Ghostty's window padding itself, at Ghostty's defaults.
- A text size change and a finished command each ask for the commands again.
- A right-click on the gutter goes to the terminal until M4 takes it.
- A Command-triple-click in the gutter selects a line, not a command's whole output, since the gutter drops Command.

### Measurements

With a new command every few milliseconds for 10 seconds and 20 stripes on screen, one query and redraw took a median
of 0.99 ms, 1.9 ms at the 99th percentile, and 2.2 ms at most.

### Limits and notes for later milestones

- Stripes after scrollback trimming and after an in-place prompt redraw rest on M1's session tests.
- An exit code of 256 is tested with a fake session on the applet side. The patch's own test stores 256.
- **M3:** the C API has no jump call, so M3 changes the patch again.

### Left to the user

- Listening to a stripe with VoiceOver. The run checked only what the accessibility tree exposes.
- **A question:** the proposal says programs cannot read command marks. A program allowed to capture a pane now sees the
  stripes, codes, and durations as pixels. No ADR rules that out. If the decision was meant to cover captures, it needs
  the user's ruling.

## M3: jumps

### What landed

One commit, "Jump between prompts in a terminal with Cmd-Up and Cmd-Down". Two terminal commands scroll to the previous
and the next prompt, from the palette, the Terminal menu, and the keys. An arrowhead in the gutter marks the prompt a
jump landed on. A command can now say why it cannot run, and whether its key stops there or goes on to the program.
The Ghostty patches gained the jump call.

### Checks

All ran on the final files, in the VM.

| Check | Result |
|---|---|
| `make fmt-check`, `lint`, `check`, `test-ci` | Pass |
| `make test-package` | 7,990 tests, 0 failures, 45 skipped |
| `make test-ghostty-patches` | 41 tests, pass |
| `make ghostty-offline-check` | Pass |
| `CommandPaletteUITests`, `ShortcutOwnershipUITests`, `PaneTreeUITests`, `TerminalUITests`, `CommandMarksUITests` | 72 tests, 0 failures |

- **Widened from the plan:** the plan did not say the patches would change. They did, so the two patch checks ran. The
  change also reached `AppletCatalogTests`.
- **Reach check:** it found a reach into access boundaries, through the two key routes that decide whether a key goes
  to a controller. Both new outcomes only withhold a key. The project's "Test Scope" rule keeps the full UI suite out,
  so the run added `TextViewerUITests`, with 34 tests and 0 failures.
- **UI runs:** none opened a session outside the build, and none left a crash report.
- **Crash reports:** the last package run left 4, all helpers that `FaultInjection.perform` ends on purpose.
- **Test cost:** each new package test takes under 0.5 seconds, but for one at about 0.9. Each new UI test takes 2.6 to
  7.8 seconds.
- **Early failures:** two new UI tests failed in their first run, from mistakes in the tests. One wheeled the wrong way.
  One sent Ctrl-C to a program on the kitty keyboard protocol, which that does not interrupt. Both were fixed.

### Review findings

| Finding | Disposition |
|---|---|
| A remapped jump key that shares its key with a uniterm command ran that command under a full-screen program, against ADR-04 | Fixed. The key now goes to the view, and the menu never sees it. The tests failed before the fix |
| With no target, Cmd-Up could not reach a command already on screen | Fixed by a best guess, below |
| A target outlived newer commands, so a later copy key would act on an older command | Fixed by a best guess, below |
| The no-marks reason blamed the shell in a tab that runs a program | Fixed. A program tab has its own wording |
| The plain-key route had no test of its own | Added |
| UTERM-013 and UTERM-061 were narrowed with no marker | Marked "Superseded in part", each with a Decision Log entry |
| A doc comment and two proposal lines were not wrapped | Fixed |

No reviewer agent has seen the fixes. The row review covers them.

The ADR check found the ADR-04 conflict in the first row above, and nothing else. It weighed the rule for an unavailable
command's key as an ADR candidate. The rule does not cut across applets yet, since only the terminal's jumps give a
reason, so it is not recorded as one.

### Best guesses made in M3

Each is in the proposal's Decision Log. The first two change a decision the proposal's autonomous review had settled.

- **Where a jump starts:** with no target and the view at the bottom, Jump to Previous Prompt lands on the newest
  command that ran or is running, and skips the idle prompt. Jump to Next Prompt does nothing there. With the view
  scrolled up, both start from the top of the view, as settled before. If this is wrong, Cmd-Up goes back to doing
  nothing while every prompt is on screen.
- **When a target ends:** also when a command starts in that tab after the jump. If this is wrong, a target lasts as
  long as its prompt is in view.
- A jump with no prompt further that way does nothing and keeps the target.
- The idle prompt is a stop. A command whose prompt was trimmed is not.
- The accent is the theme's blue, the same as a running stripe. The shapes tell them apart, which M6 should look at.
- A tab with no session gives no reason, as Clear Screen does.
- A new shell tab before its first prompt cannot be told from a shell that never marks. So the reason says only "This
  shell has sent no prompt marks", and names the shells that do.

### Measurements

A jump takes 0.2 to 0.3 ms on the main thread from the top of a scrollback with 200,000 lines before the first prompt,
and under 20 µs with the prompts at the bottom. An earlier figure of 0.1 to 0.3 ms was measured before the scroll to
the top had finished.

### Limits and notes for later milestones

- "No marks does not walk the scrollback" is pinned by its answer. The early return is checked only by reading.
- A full-screen program gets Cmd-Up and Cmd-Down only when it asks for the kitty keyboard protocol.
- **M4:** the jump target is `jumpTarget` on the tab. A copy should check it against a fresh answer when it runs.

### Left to the user

- Listening to the arrowhead with VoiceOver.

### Changes outside the repo

The implementer's scratch Ghostty tree, about 1.3 GB, is still in the session's scratchpad under `m3`. A safety hook
blocked its removal.

## M4: copies and the context menu

### What landed

One commit, "Copy a command's line or its output from a terminal". Copy Command Line and Copy Command Output are in
the Terminal menu and the palette, with no key. A right-click on a command's rows or its stripe opens a menu with the
two. A copy reads off the main thread, and writes only if nothing else wrote the clipboard since it began.

### Checks

All ran on the final files, in the VM.

| Check | Result |
|---|---|
| `make fmt-check`, `lint`, `check`, `test-ci` | Pass |
| `make test-package` | 8,021 tests, 0 failures, 45 skipped |
| `make test-ghostty-patches` | 46 tests, pass |
| `make ghostty-offline-check` | Pass |
| `TerminalUITests`, `TerminalLinkUITests`, `ShortcutOwnershipUITests`, `CommandMarksUITests` | 41 tests, 0 failures |

- **Widened from the plan:** all three patches changed, so the two patch checks ran. The change also reached
  `AppletCatalogTests` and `ReplAppletTests`.
- **Reach check:** it found a reach into security, through the bash script that carries the token, and into access
  boundaries, through the new clipboard write. Every UI class that checks either had already run. It named one
  untested case: an exported two-line `PS1` with `promptvars` off. A new test pins it, and it passed at once, with
  `TerminalCommandTests` at 42 tests and 0 failures.
- **UI runs:** none opened a session outside the build, and none left a crash report.
- **Crash reports:** the last package run left 4, all helpers that `FaultInjection.perform` ends on purpose.
- **Test cost:** each new package test takes under 2.3 seconds, but for the two-line bash prompt test at 4.4. Each new UI
  test takes 5.8 to 7.5 seconds.

### Review findings

| Finding | Disposition |
|---|---|
| A copy of a running command could read past where the output stood when it began | Fixed in patch 011. Three patch tests failed before the fix |
| Two best guesses were not in the proposal | Amended |
| Two decisions carried two amendment markers each, and one sentence was left false | Fixed |
| No test covered a right-click under mouse reporting, or a Control-click | Added. The test failed with the guard removed |
| The newer-copy test could not fail | Fixed, and seen to fail |
| The replayed-text test was weak | Strengthened. Nobody saw it fail, since nothing lets a copy reach replayed text |
| The copier kept the last copy's text in memory | Fixed, with a test that failed first |
| A 500 ms bound could not catch a main-thread read | Its comment now calls it a measurement. A new test proves the read is off the main thread |

No reviewer agent has seen the fixes. The row review covers them. One thing for it to weigh: the newer-copy test waits
200 ms for something that must not happen.

The ADR check found no conflict, no deviation, and no decision that earns an ADR. The reviewer confirmed that the
lifetime guard does not make the filed tab-close hang worse.

### Bugs found

- A read of a command that prints without pause never ended. Fixed in patch 011.
- bash with a prompt of two lines read the command line back with the prompt's last line in front. Fixed in patch 013,
  by marking the real line breaks in `PS1`.
- **Open, not confirmed:** a slow screenshot copy may overwrite something copied after it was asked for. The ADR check
  read it from the code. Filed as `bugs/20261223-a-slow-screenshot-copy-may-overwrite-a-newer-clipboard.md`.

### Best guesses made in M4

Each is in the proposal's Decision Log.

- A copy of a running command takes what it had printed when the copy began.
- A program that reports the mouse gets a right-click in the grid. A right-click on the gutter beside a command opens
  the menu anyway, since the gutter is uniterm's.
- A prompt that has run nothing, and a row with no command, have no menu.
- Ghostty still selects the word under the pointer before the menu opens.
- With marks but no finished command and no target, the copies are unavailable and say so.
- No VoiceOver action opens the menu. The palette and the menu bar are the keyboard path.
- The copied output has no final newline. A replaced copy, or one on a closed tab, says nothing.
- The menu turns off AppKit's context menu plug-ins, which had added AutoFill to it.
- The bash fix marks line breaks and does not send the line on the start mark. bash's history can hold an earlier line
  under `HISTCONTROL`, which would copy the wrong command.

### Measurements

In the VM, for an output of 57,996 rows and 406 KB: the slowest piece held the lock for 63 µs, the whole copy took
4.3 ms in 114 pieces, the main thread's longest gap was 0.25 ms, and the clipboard write took 0.12 to 0.15 ms. The first
piece of an all-blank output took 1.5 to 1.9 ms, and a command line of 400,000 characters 1.0 ms. The implementer
updated these in As built after the last fix, so the proposal holds the final figures.

### Left to the user

- Copy Command Line under the user's own starship prompt. The fault was reproduced with a plain two-line prompt.

## M5: restore

### What landed

One commit, "Bring a terminal tab's commands back after a relaunch or a reopen". A restored or reopened tab has its
stripes, codes, durations, jumps, and both copies again. The commands are saved in a file beside the saved text, and
replayed as marks that only uniterm can make. The saved layout and its versions did not change.

### Checks

All ran on the final files, in the VM.

| Check | Result |
|---|---|
| `make fmt-check`, `lint`, `check`, `test-ci` | Pass |
| `scripts/check-external-versions.sh` | Pass |
| `make test-package` | 8,053 tests, 0 failures, 45 skipped |
| `make test-ghostty-patches` | 53 tests, pass |
| `make ghostty-offline-check` | Pass |
| `LayoutUITests`, `TabsUITests`, `WindowSlotUITests`, `CommandMarksUITests` | 41 tests, 0 failures |

- **Widened from the plan:** the change reached one bug file, `bugs/20261210-quit-writes-every-tabs-scrollback-on-main-thread.md`,
  whose stated size per tab it changes.
- **Reach check:** it found a reach into stored data, into security through the marks the terminal trusts, into access
  boundaries through the new file's permissions, and into formats only uniterm reads. The project's "Test Scope" rule
  keeps the full UI suite out, so the run added `ShortcutOwnershipUITests`, `RestoredGroupAdoptionUITests`, and
  `PaneTreeUITests`, with 29 tests and 0 failures. It noted that `WindowSlotUITests` checks no restored window, so its
  run is no evidence here.
- **UI runs:** none opened a session outside the build, and none left a crash report.
- **Crash reports:** the last package run left 4, all helpers that `FaultInjection.perform` ends on purpose.
- **Test cost:** each new package test takes under 0.5 seconds, but for the save measurement at 0.9. The two new UI
  tests take 7.1 and 8.6 seconds.

### Review findings

| Finding | Disposition |
|---|---|
| A command restored by a replay took in the new session's output at the next save | Fixed in patches 011 and 012, and in the marks file. The trace confirmed it, and two tests failed before the fix |
| The test for a quit right after launch missed the path a quit takes | Fixed, and seen to fail with the fix removed |
| The recorded save cost left out the marks file | Measured again, and As built corrected |
| The proposal named no bound on the save's walk | Amended |
| An older open bug had no file | Filed, below |

No reviewer agent has seen the fixes. The row review covers them. The fix for the first finding went further than the
reviewer suggested: the save also records where rows of no command start, and the replay marks that place.

The ADR check found no conflict with an accepted ADR. It found one clash with ADR-18, which is only proposed: this
build removes a marks file that a newer build wrote. ADR-18 says its guarantee starts at uniterm's version 1. The
proposal records it under ADR Deviations as an advisory note, and the behavior stands.

### Bugs found

- A tab closed before its session started lost its saved output. Fixed, with a test that failed first.
- A quit or a close right after launch, before the replay had printed, lost the earlier output. Fixed, with a test that
  failed first. Neither fix separates from the milestone's commit.
- **Open, not confirmed:** a failed write of the replay file at a restore loses the tab's history at the next quit. It
  is older than this row. Filed as `bugs/20261223-a-failed-replay-write-at-a-restore-loses-the-tabs-history.md`.

### Best guesses made in M5

Each is in the proposal's Decision Log.

- The marks file holds the command line the shell sent, so Copy Command Line works after a restore in fish and elvish.
  Those lines are already on disk in the saved text.
- The nonce travels in a surface config field. No environment ever holds it.
- A replay mark alone carries a duration. A mark from the shell cannot set one.
- What follows the replay gets a command number of its own with no result, and stays nobody's at every later restore.
- A command running at quit comes back with no code.
- A command whose prompt was trimmed, starts mid-line, or has nothing drawn comes back as plain rows.
- The marks file has its own version 1, which only uniterm reads, and a cap of 8 MiB. Any doubt gives a plain replay.

### Measurements

Per tab on the main thread, in the VM, with debug Swift and release libghostty:

| Scrollback | Save at quit | Session start after a restore |
|---|---|---|
| 58,000 rows, one command | about 12 ms | about 10 ms |
| 29,042 commands | about 70 ms | about 75 ms |

For the large case, the save is 30 ms to read and 40 ms to encode and write, and 54 ms of the start is placing the
marks. The read and the writes were timed in two test targets and added. uniterm sets no scrollback limit, so the
pinned Ghostty's default of 50 MB of pages per terminal bounds the walk. An open bug already says a quit writes every
tab's scrollback on the main thread.

### Limits and notes for later milestones

- If the replay file vanishes before the launcher reads it and the shell sends no marks, the session keeps saving the
  old replay. Nothing is known to cause this.
- The launcher is a bash script, so `BASH_ENV` runs while the replay file with its nonce still exists. That is the
  user's own code. The shell and its start-up files never see the nonce.
- A marks file edited by hand that still fits its text can set any code, duration, or line. That needs the same user
  account, and the proposal accepts it.

### Changes outside the repo

The implementer's scratch Ghostty tree is still in the session's scratchpad under `m5`.

## Edits seen but not made by this run

`proposals.py freeze` lists edits to implemented proposals UTERM-003, 017, 042, 058, 071, 072, and 075, all from outside this
row. `proposals.py check` lists pending overrides the user has not answered on UTERM-048, 049, 052, 053, and 080.
