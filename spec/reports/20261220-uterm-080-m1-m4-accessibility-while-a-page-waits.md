# UTERM-080 M1 to M4: Accessibility Answers While a Page Waits in a Dialog

<!-- session-report owner: 606115b8-aadf-45c6-90b4-f213985b9e2e -->

Work-queue run started 2026-12-19, row 2 of 2. The run state is in `20261219-uterm-078-m1-m2-page-fullscreen.md`.

A snapshot of the app returns while a browser page waits in a dialog: the blocked page leaves the accessibility tree, and
capture, PDF output, run end, and the hang bound treat a process that serves a waiting dialog the same way.

## Status

| Milestone | Run status |
|---|---|
| UTERM-080 M1 | DONE |
| UTERM-080 M2 | DONE |
| UTERM-080 M3 | DONE, a ruling awaited |
| UTERM-080 M4 | DONE |

The row's dependency, UTERM-078 M2, is DONE. The row starts from "Finish the UTERM-078 M1-M2 row".

## M1: The card answers while the page waits

Status: DONE. Commits, in order: "Show the right dialog card when a closed tab is reopened", then "Take a page that waits on a
dialog out of the accessibility tree". The second carries the proposal and this report.

### What it does

- A page leaves the accessibility tree while its content process serves a page that waits in one of its own dialogs. The
  rule reads process ids at call time, with the opener chain as the fallback when an id cannot be read.
- A placeholder that draws nothing stands in for a page out of the tree with no card. It takes the keyboard and names the tab
  whose dialog waits. The blocked web view refuses first responder, so no path puts the keyboard in it.
- A program's click and scroll on a waiting page arrive as the user's do: WebKit holds them and delivers them once the dialog
  is answered. Its key presses and typed text are refused, since the user's keys land on the placeholder.
- A refusal names the waiting tab by title only to the user, or to a program when that tab is in its own pane. Otherwise it
  says the tab is in another pane. M2's capture and PDF refusals reuse the same rule.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make lint`, `make check` | pass |
| `BrowserAppletTests`, in the VM | 1054 tests, 21 skipped, 0 failures |
| `BrowserPageUITests` | 17 tests, 0 failures |
| `BrowserFullscreenUITests`, `BrowserRemoteUITests`, `BrowserUITests` | 53 tests, 0 failures |

No run reached a process outside the build or left a uniterm crash report. The two UI tests that hung before the fix hung
on the unfixed code, from a clone, and pass now.

### Reviews

- Review: no correctness or security bug. Fixed: a Decision Log tag that read as the user's choice, two comments, and two UI
  tests that would have failed only at their time allowance.
- Review, PLAUSIBLE: a program's click on a waiting page was refused while the user's reached it. Fixed so the two match, per
  ADR-15.
- `adr-impact`, PLAUSIBLE against ADR-14 P1 and P8: a refusal could tell a program the title of a tab it may not read.
  Fixed with the naming rule above.
- A program's scroll on a waiting page arrived in one run and not the next. The fix round first dropped that assertion,
  which the run sent back. The cause was the test, which scrolled before the page's first committed frame. WebKit drops a
  wheel then, waiting or not. With a readiness wait the scroll arrived 12 of 12 times, and the assertion is back.

### Bugs found

- A reopened tab showed another tab's dialog card. Fixed, in its own commit.
- The user's first scroll on a new pop-up did not reach the page in the VM. Filed, not confirmed, as
  `20261220-the-users-first-scroll-on-a-new-pop-up-is-lost`.

### Left to the user

VoiceOver: its cursor resting on page content when the dialog opens, and moving to the placeholder in the pop-up case.

### Riding along

`UITests/BrowserRemoteUITests.swift` also carries the capability test's change from the WebKit record work. It expects each
private capability on only where the record passes it on the running build. It rides in this commit, since the two changes
share the file.

## M2: Capture and PDF refuse a page whose process waits

Status: DONE. Commit: "Refuse a capture or a PDF of a page whose process waits", which carries the proposal and this report.

### What it does

- A capture, a PDF, and a find of a page whose content process serves a waiting dialog are refused at once. Before, the
  capture ran until the host's time bound. They use M1's rule and its helper, so the two milestones cannot disagree.
- The refusal names the waiting tab under M1's naming rule. A program hears the title only when that tab is in its own pane.
  The notice the user reads names the tab either way, since only the user reads it.
- No wire changed: the reason `page-blocked`, its code `failed`, and the reason tables are as they were.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make lint`, `make check` | pass |
| `BrowserAppletTests`, `AppletKitTests`, `WindowKitTests`, `ExecDriverTests`, in the VM | 3058 tests, 22 skipped, 0 failures |

The scope was the plan's, and nothing widened it. The changed files reach no UI test class. The two browser tests failed on
the unfixed code, and so did the three tests of the user's notice. Tests that use the new fields could not compile on the
old code, so they pin the fix.

### Reviews

- Review: no findings. Its one suggestion, that the user's notice could name the tab, is built.
- `adr-impact`: no conflict. ADR-14 P1 and P8 hold: a program hears the title of another pane's tab only with a grant.

### Best guesses

- Find is refused too, since it shares PDF output's reservation. Neither the decision nor M2 names it.
- The browser works out the user's version of the refusal at the moment it refuses, and the failure carries both. Asking
  again when the notice posts could describe a dialog already answered.

## M3: Run end and the hang bound spare a process that serves a waiting dialog

Status: DONE, as the user's decision reads. Commit: "Spare a process another tab's dialog waits on at run end". A question
on the decision's premise waits on the user.

### What it does

- A run-end rebuild of a tab with no dialog of its own reads its process identity, and ends that process only when no other
  live view uses it. It decides before the view is replaced, so a fullscreen page's handoff keeps the order it was tested
  with. A tab with its own dialog keeps today's kill.
- The hang bound does not replace a tab whose process serves another tab's waiting dialog.
- A tab that loses its process leaves the run's spared and waiting marks, so no tab stays marked on a view that recovered.

### Checks

| Check | Result |
|---|---|
| `make lint`, `make check` | pass |
| `BrowserAppletTests`, in the VM | 1067 tests, 21 skipped, 0 failures |
| `BrowserRemoteUITests`, `BrowserFullscreenUITests` | 35 tests, 0 failures |

Seven of the new tests failed on the unfixed code, from a clone. Three pin behavior both trees share, and one unit test
could not compile there. The timer probe of bullet 5 passed: a dropped pop-up's timer never ran after the answer.

### Reviews

- `adr-impact`: no conflict.
- Review: one comment fixed. One finding on the decision's premise, "Dropping its view ends its document without the kill",
  was probed and confirmed. It is in the next section.

### The premise, probed

In the VM on macOS 26.6.2, with a spared opener that shares the run pop-up's process:

| Probe | This change | Before it |
|---|---|---|
| Pop-up in `while (true) {}` at run end | No kill. The opener stays frozen: it did not answer within 5 s | The kill ends the opener's page |
| Pop-up looping on synchronous requests | The run's requests go on after the run: 16,297, then 18,348 and 20,305 at 2 s and 4 s | The count stops at the run's end |
| Pop-up runs `opener.confirm('x'); fetch('/after')` | After the user answers, `/after` arrives once | The kill means `/after` never arrives |

So dropping a view does not stop its page's code while the page is busy, or while it waits inside the opener's dialog.
WebKit cannot end one page of a shared process, so only a kill stops the code, and a kill takes the opener's page too.

This is a known limit, recorded 2026-12-20 by the work-queue run. It needs a program that hangs or misbehaves on purpose. The opener stays frozen or the code finishes, and the user can rebuild or close the tab. A marker for this case was considered and not built.

## M4: A blocked page in fullscreen returns to its pane

### What the probe found

On macOS 26.6.2, 26.7.4 and 27.3, three runs per case, a fullscreen pop-up whose opener waits in `alert()` cannot leave fullscreen, and `cancelOperation` does not help. So M4 ships the user's fallback only. It sends no `cancelOperation` and never switches on the macOS version.

### What changed

- While a page of its process holds the screen with WebKit's window up, a dialog is dismissed one turn after it starts. A notice on the load-failure strip names the tab, and VoiceOver hears it through `NSApp` from any Space.
- The 10 s fullscreen bound never offers Replace Page or End Page for a page that waits on another tab's dialog. A closed page in WebKit's window is matched to its process by id plus start time.
- An opener due a rebuild after a run is rebuilt, by M3's rule. That ends the fullscreen page too, and its notice says so.

### Checks

- `make lint`, `make check` and `fmt-select`: pass.
- `BrowserAppletTests`, `WindowKitTests` and `AppletKitTests` in `uniterm-ui`: 2977 tests, 22 skipped, no failures.
- `BrowserFullscreenUITests`, `BrowserPageUITests` and `BrowserRemoteUITests` in `uniterm-ui`: 53 of 53 passed.
- The new UI test also passed in `uniterm-ui-267` (26.7.4) and `uniterm-ui-27` (27.3).
- No uniterm crash report. One expected `ListConverterHelper` abort that a test causes on purpose.
- The step-2 bound tests and three of the four dialog tests failed on the unfixed code. The rebuild-notice test was written after the code, so it pins the notice.

### Best guesses

- The bound restarts its wait while WebKit's window is gone, and dismisses the dialog while the window is up.
- The dismissal is deferred one turn.
- A closed page in WebKit's window is covered.
- The notice's wording is a best guess.

### Pending overrides on the user's decision, for the user

The decision is "What happens to a blocked page in fullscreen?".

- An opener due a rebuild after a run is rebuilt, which ends the fullscreen page. The decision says nothing dies. M3's rule wins here, and the path into this case was not probed.
- The dismissal happens only while WebKit's window is up. After a tab switch takes it away, the dialog waits for the user, who can reach its card then.

### Reviews

- `adr-impact`: no conflict. It named one candidate for an ADR: uniterm dismissing a dialog the user never saw. It is left to the user.
- The review had 7 findings and 2 notes. All were fixed, or recorded as pending overrides.
- Left open: a second, identical notice while the banner is still up is not announced again. The status bar still records it.
- The freeze check flagged hunks in UTERM-003, 017, 042, 058, 072 and 075. All have origin `other`, and none is this run's.
- Hearing the notice with VoiceOver is left to the user.

## Row review

- `adr-impact`: no conflict, no uncovered decision.
- Review: no cross-milestone defect. Every milestone reads the waiting-dialog rule the same way.
- Fixed: the user's ruling on M3's known limit is in the Decision Log, with the decision's premise sentence and "Leaves undone" amended to match. The bug file says the limit is accepted.
- Fixed: stale comments in `PageWaits`, `BrowserApplet` and `BrowserTab.rebuildAfterRun`, and the run-end file's header.
- Fixed: test helpers that each milestone had copied now live in `PopUpFixtures.swift`. No assertion changed.
- Checks: `make lint`, `make check`, and `BrowserAppletTests` (1076 tests, 21 skipped, no failures).

## Row finished

The row moved from `queue.md` to `history.md`. The proposal stays `accepted` until the user answers the two pending overrides on "What happens to a blocked page in fullscreen?". `proposals.py check` refuses an implemented proposal with an unanswered override, and freezing it first would make the answer a correction of fact.
