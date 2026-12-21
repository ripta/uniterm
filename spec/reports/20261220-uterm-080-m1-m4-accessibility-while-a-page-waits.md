# UTERM-080 M1 to M4: Accessibility Answers While a Page Waits in a Dialog

<!-- session-report owner: 606115b8-aadf-45c6-90b4-f213985b9e2e -->

Work-queue run started 2026-12-19, row 2 of 2. The run state is in `20261219-uterm-078-m1-m2-page-fullscreen.md`.

A snapshot of the app returns while a browser page waits in a dialog: the blocked page leaves the accessibility tree, and
capture, PDF output, run end, and the hang bound treat a process that serves a waiting dialog the same way.

## Status

| Milestone | Run status |
|---|---|
| UTERM-080 M1 | DONE |
| UTERM-080 M2 | QUEUED |
| UTERM-080 M3 | QUEUED |
| UTERM-080 M4 | QUEUED |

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
