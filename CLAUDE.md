# uniterm

uniterm is a unified terminal emulator for macOS. See [README.md](README.md) for the overview.

## Coding Standards

@~/.claude/coding-standards-current/profiles/swift-macos-app.md
@~/.claude/coding-standards-current/languages/lisp.md
@~/.claude/coding-standards-current/languages/janet.md
@~/.claude/coding-standards-current/languages/lisp-embedding.md

These imports stand in for a future `swift-macos-janet-host` profile. Promote them to a real profile once the
combination is proven here.

## Stack Decisions

- Swift is the host language.
- AppKit owns the window, the pane tree, and applet hosting. The `swift-macos-app` profile assumes SwiftUI. Here, its
  SwiftUI rules apply only to SwiftUI code.
- SwiftUI is allowed for small leaf views, such as status bar segments and widgets.
- libghostty provides terminal emulation. Its API is unstable. Pin it to an exact version.
- Janet is the embedded scripting language. It backs the REPL applet and the scripting API.

## Applet Attributes

- When an applet has a concept such as a current directory, that value flows explicitly through the applet contract.
  It never rides on hidden behavior in a library, such as libghostty passing state from one terminal to the next.
- uniterm need not sit in the middle of everything. Not every attribute needs plumbing, and not every behavior needs
  a setting.
- Whenever implicit inheritance or hidden state flow turns up, raise it with the user as an explicit decision, either
  way. Do not silently keep it or silently replace it.

## Interface Guidelines

- Read [docs/interface-guidelines.md](docs/interface-guidelines.md) before adding or changing a command, a key, a
  control, or anything a script or a program calls or receives. It says which key an action gets, when a button may
  refuse keyboard focus, which shared piece an applet uses, and how script-facing places, handles, and events are
  named.
- When a review settles a new standard for the interface, add it to that page in the same change.

## Saved State

- Read [docs/saved-state.md](docs/saved-state.md) before changing what uniterm or an applet saves. It says when a
  version is bumped and what a build keeps when it cannot read saved data.

## Retries

These rules cover retries in uniterm's own code. "Flaky Tests" below covers tests and CI jobs.

- Every automatic retry has a limit on its tries or its total time. When the limit runs out, the failure is shown with a
  way to try again.
- A retry may go on without a limit only when it is cheap, its wait is capped, and it ends with its owner, such as a
  pane. Its design says why.
- Waits grow exponentially, up to a stated longest wait. The first retry may be immediate. A short wait for something
  local, such as a lock, may use a fixed interval with a limit on the total.
- Who is waiting sets the longest wait. When a user is waiting, it is a few seconds, and the total is limited too.
  Background work may wait minutes or hours.
- State when the count of failures resets, such as after 10 seconds of healthy running. A user's own Try Again starts at
  once.
- A server's `Retry-After` can lengthen a wait, never shorten it. Add jitter when many clients could retry against the
  same server.
- Retry only what is safe to repeat and might succeed the next time. A refusal or invalid input fails at once.

## UI Feedback

uniterm is UI-heavy, so the user's hands-on reviews produce a steady stream of tweaks.

- A UI change from a review does not need a proposal. Building it now is always one of the options offered.
- Default to building visual and interaction polish directly. Review, test, and commit it like any other change.
- A mockup first helps when the change is a new interaction. A Design canvas artifact works for this.
- Keep proposals for changes to contracts, ADRs, or rules that cut across applets, such as shortcut ownership.

## Test Scope

The full UI suite takes about 91 minutes of test time, and outside a VM it needs the screen left alone. That is the sum
of the 52 class times that CI run 52141381105 recorded on 2026-12-27. Run it only when the change calls for it.

- For a small or local fix, run the regression test and the tests the change reaches. For a change to tests alone,
  `make test-changed` chooses and runs them as CI does. `DRY_RUN=1` shows the plan first, and `BASE=<ref>` widens it to
  a range. `make test-app-select` and `make test-package-select` run named tests.
- For a source change, `make test-changed` runs the package tests the change reaches, and the UI classes that
  `scripts/ui-test-map.txt` lists for what changed. For a changed module it adds the classes of each helper built from
  it, and those of each applet it serves. A module that every applet uses, or all but one, adds the smoke set instead of
  the applets' classes.
- The map is a guess. Add each class whose tests check the changed behavior, and run it with
  `make test-app-select UI_TESTS='...'`.
- A new app source target, helper, file under `App/`, or UI test class needs an entry in the map, and `make check` fails
  without one. A miss that the nightly full run finds is fixed together with its map entry.
- A plan that holds the full UI suite stops and runs nothing. Then pick the UI classes by what the diff touches, and run
  `make test-package-changed` for the package tests.
- Do not rerun the full `make test-app` suite after every fix.
- Before pushing a branch, run the UI classes its change reaches on the final tree. An owed class holds the push, not
  the commit.
- A change to where panes or tabs open also runs `ScreenshotReviewUITests`.
- A milestone, a row review, and a final review run the UI classes whose tests check the changed behavior. Being a
  milestone or a review is not a reason for a full run.
- A change that every UI test passes through is not a reason for a full run either. The launch path and command
  dispatch are examples. Every test launching the app does not mean every test checks the launch. Run the classes
  that test the changed behavior.
- Run the full suite only for a change to shared UI test helpers, or when the user asks for it.
- A helper is shared only when the tests that use it cannot be listed, such as `UnitermUITestCase`. A helper file
  with a known set of callers is not shared. Run the classes that call it. A new target in the UI test bundle is not
  a reason for a full run either.
- A `/work-queue` plan names the UI classes for each milestone and review. It names the full suite only under the
  bullet above.
- `ci.yml` selects a pull request's tests with `scripts/ci-select.py`. See "What CI runs" in `README.md`. Once the
  `nightly` workflow is on `main`, its full run is the backstop for what a scoped check or a subset skips. Until then,
  run what a subset skips yourself.
- When a pull request's CI warns about the nightly full run, read the issue it names before going on. A failure there
  is a defect. When your change fixes it, or adds its entry to `spec/flaky-tests.md`, close the issue once that change
  is on `main`.
- When `TerminalSessionIntegrationTests` fail with `surfaceCreateFailed`, check whether the display was off during the
  run, with `pmset -g log`. On 2026-11-06 every failing run fell in a window when the display was off, and the tests
  passed outside it. That is a correlation. The cause is not confirmed.
- After a package test run that uses WebKit, look in `~/Library/Logs/DiagnosticReports` for `ExcUserFault_xctest`
  reports newer than the run's start, and account for each one. A restart of WebKit's network process leaves such a
  report while every test still passes. In the app, that restart drops session cookies.

## Where UI Tests Run

Each machine saves whether its UI tests run in a Tart VM or directly on it. See "Where UI tests run" in `README.md`.

- Run UI tests only through `make`, which follows the choice. Never call `xcodebuild test` or a `-here` target by hand.
- When a run stops because the machine has no choice, ask the user, with the VM recommended. Then run
  `make ui-test-setup UI_TEST_RUNNER=vm` or `UI_TEST_RUNNER=host` with their answer. Never choose for them.
- When setup stops before a download, tell the user its size and ask. Add `UI_TEST_VM_DOWNLOAD=1` only once they agree.
- When the VM cannot start, say so. Never switch to `UI_TEST_RUNNER=host` to get past it without asking, since that
  takes over the user's screen.
- A VM run leaves the screen free and cannot reach the user's apps. So "UI Runs and Other Apps" below applies only to
  runs directly on the machine. After a VM run, read the crash reports it names, in
  `.build/ui-test-vm/<VM>/crash-reports`.
- A machine may have two VMs. A run takes a free one by itself, and waits when both are busy.

## UI Runs That Cannot Start

A run directly on the machine may ask the user for Touch ID, to let XCTest enter Automation Mode. The prompt is the
user's checkpoint. macOS remembers the approval for hours, so not every run asks.

- Start UI runs like any other check. Do not announce a run, and do not wait for the user first.
- Never suggest removing the prompt, such as with `automationmodetool enable-automationmode-without-authentication` or
  `DevToolsSecurity -enable`.
- "Timed out while enabling automation mode" means nobody answered the prompt within 60 seconds. Report the error as it
  is, and run again. The session cannot see whether the prompt appeared, so do not guess.
- "Authentication canceled" means the user declined, usually because they needed the screen. Do not retry at once. Run
  again at the next natural point, such as after the next round of fixes.
- In an unattended run, a timeout usually means the user is away. Record the UI classes as not run. Run them again once
  the user is back, without being asked.
- UI tests that cannot start never hold up a `/work-queue` milestone or row. Commit on the other checks. Name the UI
  classes as not run in the As built block, the session report, and the final report. This does not cover UI tests that
  ran and failed.

## UI Runs and Other Apps

A local UI run can crash apps that are not uniterm. Apple's `XCTAutomationSupport` gives an app one automation
session for each `testmanagerd` that reaches it, and a second session leaves a handler that crashes the app as the
run ends. So a run crashes an app when it reaches the app under a daemon other than the one that gave the app its
session. Runs crashed Finder, WezTerm, and Chrome this way. See
`spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md` and
`spec/reports/20261210-ui-run-app-crash-cause.md`.

- Never end `testmanagerd`, and never suggest ending it, with `killall`, `kill`, or `launchctl`. A new daemon is
  what puts every open app at risk. Two of the three restarts behind the crashes were such a command, typed by hand.
  See "Why the daemon restarted" in the report above.
- The daemon also exits by itself after about an hour idle, and the next run starts a new one. launchd logged
  "service inactive" for it on 2026-12-17, about 55 minutes after its last run, with no crash report. So an idle gap
  of about an hour or more ends the daemon that gave an app its session.
- After each local UI run, list `~/Library/Logs/DiagnosticReports` and its `Retired` folder. Look for reports
  newer than the run's start that are not uniterm's, such as `testmanagerd`, Finder, or another app.
- Read each such report before acting on it. It counts against the run only when its process is `testmanagerd`, or
  when `XCTAutomationSupport` is among its loaded images. The crashes this section is about all held that library.
- A crash of uniterm itself is different. uniterm is built without libghostty's own crash reporter, so macOS writes
  its usual report for it. A run in the VM and a CI shard fail when such a report names uniterm, even when every test
  passed. A run directly on the machine does not fail for it, so read the folder as above.
- A crash of another app never stops the UI runs. Name each report in the session's report, with its process and its
  crashed thread, say whether it counts, and go on.
- A session that cannot read that folder says so after the first UI run. It does not go on as if the folder were
  clean.
- No test drives an app the user may have open, such as Finder or Calculator. A test that needs another app in front
  brings the test-owned app forward, through `bringOtherAppForward` in `UITests/OtherAppForeground.swift`.
- Each UI run through `make` ends by listing, on stderr, every process outside the build that it opened a session
  into. Each entry names the process, its pid, and the test that was running. Tell the user each entry at once, and
  name it in the session's report. The reach is harmless under this daemon. After a restart, the next run that reaches
  the process crashes it.
- A CI shard fails when its list names a process outside the build. A local run does not fail for that, and the entry
  is the session's to report.
- A run whose list could not be read fails, even when its tests passed. Its reaches are unknown, so say so to the
  user. Do not treat it as a clean list.
- The UI targets keep each reached app that still runs in a record per user, in
  `~/.local/state/uniterm/ui-run-record/`. The run's closing summary says to reopen each one now, with the step for
  its kind. Pass that to the user at once.
- A run warns at its start when a recorded app still runs and the daemon that reached it does not. The run goes on. An
  open app never blocks a run, so do not hold a run back for one or ask the user to reopen it first. Pass the warning
  on in the run's report.
- The record never stops a run or changes its result. A run that cannot read or write it warns and goes on. Pass that
  warning on in the run's report too.
- Never delete or edit the record or its markers. Never quit, end, reopen, or kickstart an app that a warning or a
  closing summary names, and never run a command either one prints. Pass the text to the user.
- The user works in a terminal multiplexer, so a crash of the terminal app does not end its shells.

## Flaky Tests

Every CI rerun costs a macOS runner for a whole shard, about 18 minutes, plus the wait for a free runner. Fixing a flake
pays for itself, so this project goes further than logging it.

- A flake seen in CI is fixed now, not only logged in `spec/flaky-tests.md`. This holds for a test that is likely to be
  flaky too, such as one that waits on timing or on another window, even before CI catches it.
- When the cause is known, fix it in the same session. Land the fix as its own PR when the current work cannot carry
  it.
- When the cause is unknown, add the tracing or logging that would name it at the next sighting, and land that. The
  entry in `spec/flaky-tests.md` says what the new evidence will show and where to read it.
- The fix follows the rules in `spec/flaky-tests.md`: never a retry, a longer wait, or a weaker assertion.
- A CI job that failed from a flake is not rerun until a fix or new tracing for it has landed. This overrides the
  merge-fix loop's rule that allows one rerun of a flaky check.
- A job that never ran gets a rerun. An example is a job GitHub cancelled because no runner picked it up. Rerun only
  that job, with `gh run rerun --job <id>`. Never use `gh run rerun --failed` when a flaked job is among the failures.
  It reruns the flaked shard too.

## External Versions

- Every external version stays at 0 until uniterm's maintainers declare it version 1. An external version is one that a
  program or file uniterm does not build names or checks. See UTERM-063 and "Wires and versions" in `docs/glossary.md`.
- The declared-stable list is `spec/declared-stable-versions.md`. Only uniterm's maintainers add to it, and an addition
  is the declaration. A session never adds to it to make `scripts/check-external-versions.sh` pass.
- A breaking change to an external interface at 0 lands in place, without a new version. An older program's message is
  read with its old meaning or refused, never reinterpreted.

## Queue Rows That Wait on CI

- Some queue rows wait on something only CI can produce, such as a failed job or a count of clean runs. Their note
  names `make ci-waiting-evidence`.
- A `/work-queue` run runs `make ci-waiting-evidence` once, while it plans. The command reads GitHub, so it needs the
  sandbox off.
- A row whose line says WAITING is held for that run, the way a run note holds a proposal. Pass `--hold` for its
  proposal to `proposals.py next`. The row takes no `next N` slot, runs no milestone, and gets no report. The plan
  names it as held in one line.
- A row whose line says FIRED runs as usual. So does a waiting row the user names by its ID.
- A fired row may sit behind a waiting row of the same proposal, which would hold it. Move the fired row above that
  proposal's waiting rows in `queue.md` first, then leave `--hold` off for that proposal. The rows still waiting stay
  out of the run.
- When plan mode refuses the command, ask the user to run `! make ci-waiting-evidence`.
- No run repeats a test or reruns a CI job to make a row's trigger fire.
- The command lists the jobs whose logs GitHub would not serve. It cannot judge those, so read them by hand.
- When a waiting row finishes, remove its check from `scripts/ci-waiting-evidence.sh`.
- The command also counts pull request runs toward the next first-try measurement, full runs only. That check has no
  queue row and holds nothing. When it says FIRED, run the command it names, and compare the result with the report
  the command names. Then move the check's start, or remove the check.
- The command also reports each flaky-test entry that carries a Count line in `spec/flaky-tests.md`: its streak of
  clean CI runs since its fix, against a target of 3N. These checks have no queue row and hold nothing. When one says
  FIRED, read the failures it lists, then move the entry to Fixed by the rule in `spec/flaky-tests.md`. An entry that
  gets a fix and an N gets a Count line in the same change.

## Git

- You may commit without asking first.
- Keep each commit to one logical change.
- Pushing still needs approval.

## Landing Branches

- Land batches as serial PRs, each opened against `main` after the one before it merges. Do not stack PRs.
- A fix to a lower PR in a stack forces a rebase of every PR above it. Each rebase reruns full CI, which takes six
  macOS jobs against GitHub's cap of five at once.
- Stacking pays off only when batches pass on the first try. Here, failures and reruns took 37% of CI's macOS minutes
  in one measured landing run, and most batches needed a fix. See `spec/reports/20261205-ci-package-job-speed.md`.
- Revisit this once first tries pass reliably.
