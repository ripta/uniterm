# UTERM-079 M1-M2: A Tab Can Run the uniterm Command

<!-- session: 366c567a-2d80-4524-8274-ebe2bf4d4c7e -->

Work-queue run started 2026-12-21, row 1 of 1. This report carries the run state.

A uniterm tab finds its own app's `uniterm` command through the pane command folder, and its `UNITERM_SOCKET` names
its own app. Shells outside uniterm get an installer note that names the `PATH` line, and the docs name the install
step.

## Run state

The run starts from "8< --- snip ---", on `develop`. The specs live in this repo, so the code commits are the specs
commits.

| Milestone | Run status |
|---|---|
| UTERM-079 M1 | DONE |
| UTERM-079 M2 | DONE |

No row is held or blocked. `proposals.py next` skipped no row. The row is finished: UTERM-079 is implemented, and
its row moved to `history.md`. The run is serial, with no row branch or worktree. No
pins.

`make ci-waiting-evidence`, run once at plan time: the waiting row UTERM-060 M5 is still WAITING, and so is the
first-try measurement check, at 4 of 50. The flaky-test Count lines are all WAITING. GitHub would not serve 48 app job
logs, listed by the command. None bears on this row.

This Mac has no Xcode, so builds and package tests run in the Tart VM `uniterm-ui` through
`scripts/run-ui-tests-in-vm.sh`, and UI classes run through `make test-app-select`.

## Best guesses from the plan

- The `uniterm` link in the pane command folder is made by the app's build phase, not committed to
  `Support/ghostty-bin`. A committed link would dangle in the source tree, where package tests point their panes. If
  wrong, the link moves into the source folder and the build phase's `rsync` copies it.
- The listener binds and claims its address before the terminal engine is built, and the engine takes the address at
  construction. This is the first of the two options M1 names. If wrong, the engine learns the address later, with a
  test that it does so before the first pane.
- The install command's menu title becomes a named constant, the second route the proposal's risk names. If wrong, the
  docs test reads the title through the command list instead.
- The installer learns the user's shell through an input the app fills from `SHELL`, so its note can give the fish
  line. If wrong, the installer reads the environment itself.

## M1: A tab runs its own app's command against its own app

Status: DONE. Commit: "Let a tab run its own app's uniterm command", which carries the proposal and this report.

### What it does

- The app's copy build phase makes the link `ghostty-bin/uniterm` to `../../Helpers/uniterm`, and lists it among the
  phase's outputs. The bundle folder keeps its name. Swift names and doc comments call it the pane command folder.
- A pane's launch environment appends that folder to `PATH` and sets `UNITERM_SOCKET` to its own instance's address.
  A launch's own values still win.
- A uniterm started from a tab drops every `PATH` entry equal to the `GHOSTTY_BIN_DIR` it inherited, read before the
  scrub.
- A new start step in `ScriptHost` binds the listener and claims the well-known address before the terminal engine is
  built. The engine takes the pane address as a required argument. The address is the well-known path for the owner,
  and `<pid>.sock` otherwise, including when scripting fails or the folder cannot be made.
- The helper records where its address came from. An unreachable address from `UNITERM_SOCKET` names the variable,
  says the instance may have quit or run without scripting, and names `--socket`.
- `make test-helper-sandbox` runs `scripts/check-pane-command-folder.sh`. It checks the folder's contents, the link's
  target, and `codesign --verify --strict` on the app.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| Planned package classes plus `ScriptStartupTests`, `TerminalEngineStartTests`, in the VM | 165 tests, 0 failures |
| `make test-helper-sandbox`, in the VM | pass, with the new bundle check |
| `PaneCommandUITests`, `ScriptRunUITests`, `TerminalUITests`, in the VM | 22 tests, 0 failures |
| Review fixes: `ScriptRunCommandTests`, `CommandIdentityRunTests`, `ScriptCommandTests`, `ScriptFileSendTests`, in the VM | 27 tests, 0 failures |
| Full `make test-package`, in the VM | 7726 tests, 45 skipped, 0 failures, in 910 s of test time and about 16 minutes wall time. The log store pass ran 4 tests, 0 failures |

The UI run opened no session outside the build, in 22 endpoint requests, and left no crash report. The full package
run left six helper crash reports in `.build/ui-test-vm/crash-reports`: two from DocumentDecoder, three from
ImageDecoder, and one from ListConverter. The script's summary shows the image and document reports as `SIGABRT` from
`FaultInjection.perform`, the helpers' own crash-injection tests. One ImageDecoder report is stamped 06:22, before
the run, which may be VM clock skew. It was not looked into. No report names uniterm. The host has no `ExcUserFault_xctest` report newer than
the run.

### Scope

The plan's list ran as approved. The reach check found a reach: the change decides which app a pane's command reaches,
and when the listener that checks the command's identity binds. So the package run widened to the full suite, as the
plan said it would. The UI classes stayed as planned, per the project's Test Scope rule.

Test cost: each new package test took 0.4 s or less. The real-shell tests took 0.05 to 0.23 s. The two
`PaneCommandUITests` took 2.3 s and 7.8 s.

### Best guesses and deviations

- The listener-first option worked, so no later hand-off was needed. The engine's required argument stands in for a
  separate ordering test, since the order is a data dependency. The reviewer agreed.
- An instance with no home folder has no path to name, so it sets no `UNITERM_SOCKET`. The helper cannot find the
  well-known address without a home either, so nothing falls back to it. The M1 bullet is amended to say so, with a
  Decision Log entry marked as a run best guess.
- An empty `PATH` gains only the folder, with no empty entry a shell would read as the current directory.
- The REPL's unreachable text is unchanged. The app always passes the REPL its socket by flag.
- The package tests build a pane command folder of their own with a stand-in command, since they have no built app.
- A first draft of one environment test replaced the engine while a session was alive, and `xctest` died with
  signal 11. The test was split into two, one engine each. The crash looks like freeing a Ghostty app with a live
  surface. It was not investigated further.

### Review

- Amendment: the failed-folder bullet did not cover an unknown home. Fixed by the amendment above.
- Style: one string literal ran to about 108 columns. Fixed.
- Trace: the test of a link to another build found on `PATH` would pass on the base commit. An existing test owns the
  refusal through `--socket`. Kept, with a doc comment that names what the link and variable route adds.
- Note, not acted on: the test that a pane with no address sees no inherited one also passes on the old scrub. It
  guards the bullet.
- `adr-impact`: no conflicts. ADR-01, 04, 07, 10, 13, and 14 consistent. No uncovered decision.

### Edits this run did not make

`proposals.py freeze` reports hunks with origin `other` in UTERM-003, UTERM-017, UTERM-042, UTERM-058, UTERM-072,
and UTERM-075. `proposals.py check` reports pending overrides on UTERM-048, 049, 052, 053, and 080, and says UTERM-080
and UTERM-082 have every milestone finished. They are left for the user.

## M2: Other shells are told how to install the command

Status: DONE. Commit: "Tell other shells how to reach the uniterm command", which carries the proposals and this
report.

### What it does

- The installer's usual `PATH` folders drop `~/.local/bin` and `~/bin`. So the note prints for the default folder.
- The note says to add the folder if it is not on `PATH` already. It gives the exact line for zsh in `~/.zshrc` and
  bash in `~/.bash_profile`, and for fish in `~/.config/fish/config.fish` when `SHELL` names fish. The app passes
  `SHELL` to the installer.
- A folder whose path holds a double quote, a backslash, a dollar sign, a backtick, a line break, a colon, or an
  exclamation mark gets a note with no exact line, since a pasted line could not keep it literal.
- The menu title lives once, in `ScriptWire`. WindowKit's menu item, palette entry, and save panel title read it, and
  so does the helper's refusal text in `ScriptRuntime`.
- `docs/scripting.md` has a section before Identities on running the command: a tab already has it, other shells
  install it, a no-integration tab whose startup file sets `PATH` keeps `$PATH`, and what a tmux server's shells reach.
- The presenter's header says it must run in a uniterm terminal pane.
- UTERM-003 carries "Superseded in part by UTERM-079" on its address and installer bullets, with a Decision Log entry.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| `ScriptCommandInstallerTests`, `CommandLineToolDocsTests`, `ScriptCommandTests`, `CommandMenuTests`, `CommandRegistryTests`, `CommandPaletteTests`, `LaunchGateTests`, `ProgramBudgetDocsTests`, in the VM | 112 tests, 0 failures, before and after the review fixes |
| `build`, in the VM | succeeds, so `AppDelegate` compiles |
| Full `make test-package`, in the VM | 7734 tests, 45 skipped, 0 failures, in 978 s of test time and about 16 minutes wall time |

The full run left five helper crash reports in `.build/ui-test-vm/crash-reports`, all `SIGABRT` through
`FaultInjection.perform`, the helpers' own crash-injection tests. One is the 06:22 ImageDecoder report seen after M1.
No report names uniterm. The host has no new report. No UI class tests the install command or its title, so no UI
class ran.

### Scope

The plan's list ran, plus `CommandRegistryTests`, `CommandPaletteTests`, and the VM `build`, which the implementer
added because they read the title or compile `AppDelegate`. The reach check found a reach: the `PATH` line is shell
code a user pastes into a startup file, so the character guard is an injection boundary. The package run widened to
the full suite, as the plan said it would.

Test cost: `CommandLineToolDocsTests` runs 2 tests in about 0.002 s, and `ScriptCommandInstallerTests` 14 tests in
about 0.010 s.

### Best guesses and deviations

- zsh and bash always get their line. fish gets its line too when `SHELL` names fish. This is the proposal's literal
  reading.
- A folder with a character a pasted line cannot keep literal gets no exact line. The colon and the exclamation mark
  joined that list in review.
- The title constant moved to `ScriptWire`, the lowest module both WindowKit and `ScriptRuntime` depend on. The
  Janet isolation check forbids a WindowKit test from importing `ScriptRuntime`, so a test could not pin the refusal
  text to a WindowKit constant. `CommandTitles.installCommandLineTool` stays as an alias, so the app needs no new
  import. This departs from the plan's WindowKit placement. If wrong, the constant moves back and the refusal text is
  pinned by its literal again.

### Review

- The docs said a tmux server's shells reach the uniterm that started it even after it quits. Wrong: an owner's tab
  names the well-known address and reaches the next owner, and another instance's tab finds nothing once it quits.
  Fixed.
- The docs test's `$PATH` check passed on the example line alone, so the no-integration paragraph was unpinned. Fixed.
- The refusal text was pinned by a literal, so a rename would leave it stale. Fixed by the shared constant.
- Two title assertions compared a value with itself. Kept, with a doc comment naming the hard-coded title they catch.
- An awkward `init` doc comment and note wording, and a stray fragment in the As built block. Fixed.
- A colon or an exclamation mark in a folder name would break a pasted line. Fixed, with tests.
- SourceKit's `Sendable` warning on the installer did not reproduce in a package build. It is editor noise on an
  unchanged line.
- `adr-impact`: no conflicts. ADR-17's same-words principle holds through the shared title.

## Row review

The holistic review of M1-M2 found one proposal finding and four notes. It found no correctness, security, or
plan-conformance finding. `adr-impact` found no conflicts. It called placing the title constant in `ScriptWire`
consistent with ADR-13, since a plain string is not a wire message. It raised one borderline candidate: an instance's
identity is never inherited from a parent instance. The proposal's Decision Log already declined that candidate on
2026-12-15, so it is not recorded again.

Fixes, committed as "Log the installer's line guard and fill in the docs":

- M2's choice to give no line for a folder with a character a pasted line cannot keep literal gets its own Decision Log
  entry, marked as a run best guess.
- The docs section adds that an installed `uniterm` earlier on `PATH` wins, that a link to another build is refused
  with this app's own command named, and that a tab of a uniterm whose scripting failed answers not reachable.
- `scripts/check-pane-command-folder.sh` fails an empty folder with its intended message under bash 3.2 too.
- Two comments read plainly: the one on `startScripting`, and the header of `ScriptStartupTests`, which no longer names
  a sibling class.

Checks for the fixes: `make fmt-check`, `make lint`, and `make check` pass. `CommandLineToolDocsTests` and
`ScriptStartupTests` in the VM ran 7 tests, 0 failures. `make test-helper-sandbox` in the VM passes with the edited
script. The script run by hand on an empty folder prints its message and exits 1 under `/bin/bash` 3.2 and Homebrew
bash. The reach check did not run again: the fixes change docs, comments, a proposal, and a test script's error path.
The script's empty-folder layout is left in the session scratchpad.

## Final review

The final review over the run's range found nothing. `proposals.py check` reports nothing on UTERM-079 or UTERM-003,
and `freeze` with every run commit reports no hunk from this run. The range adds or edits no ADR. `adr-impact` found
no conflict: ADR-03, 07, 10, 13, and 14 are consistent, and the shared title follows ADR-17's same-words principle.

## Commits

1. "Let a tab run its own app's uniterm command"
2. "Tell other shells how to reach the uniterm command"
3. "Log the installer's line guard and fill in the docs"
4. "Finish the UTERM-079 M1-M2 row"
5. "Close the UTERM-079 M1-M2 run report"

The first two commits were reworded after they were made, before anything was pushed. Their bodies opened with the
behavior before the change, which the commit style forbids. Their trees, authors, and dates are unchanged.

## Left for the user

- The freeze hunks with origin `other` in UTERM-003, UTERM-017, UTERM-042, UTERM-058, UTERM-072, and UTERM-075.
- The pending overrides `proposals.py check` reports on UTERM-048, 049, 052, 053, and 080.
- UTERM-080 and UTERM-082 have every milestone finished but are not marked implemented.
- The best guesses most worth a look: the title constant in `ScriptWire` instead of WindowKit, and the list of folder
  characters that withhold the installer's `PATH` line.
- No UI class ran for M2 or the row fixes, since none tests the install command, its title, or the docs.
