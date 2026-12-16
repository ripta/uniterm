# UTERM-080: Accessibility Answers While a Page Waits in a Dialog

**Status:** draft
**Created:** 2026-12-10
**Updated:** 2026-12-15

## Dependencies

None.

## Impacts

None known.

## ADR Deviations

None.

## Summary

A snapshot of the app returns while a browser page waits in its own dialog. The card answers alone, so a UI test and VoiceOver can read it.

## Motivation

A page called `confirm()` in a browser pane, and uniterm showed its dialog card over the page. A UI test then asked whether the card's note existed. The XCTest runner logged a snapshot fetch from testmanagerd with a 65-second wait, and the test's 1-minute allowance ended it first. The Light and Dark runs stopped at the same query. A UI spike on 2026-12-15 confirmed the bug and its cause, under "Facts checked on 2026-12-15". VoiceOver was not tried.

The likely cause is in `BrowserView.show(page:)`. It stacks the error page, the dialog card, and the pause view above the web view. The web view stays in the accessibility tree. While the page waits in `confirm()`, its content process does not answer, so a snapshot that asks the web view for its tree does not return. Nothing in `Sources/BrowserApplet` hides the web view from accessibility. `BrowserView` is itself an accessibility group.

Two UI tests avoid the query on purpose. See the doc comment on `testADialogInAControllersTabShowsTheControllerNoteLight` in `UITests/BrowserRemoteUITests.swift`. No test queries the card while the page waits.

The bug is filed as `spec/bugs/20261206-accessibility-stalls-while-a-page-waits-in-a-dialog.md`.

### Facts checked on 2026-12-15

A throwaway UI test opened a page in the user's own browser tab. The page called `confirm()`, and the test timed one
query for the card, `browser-dialog`, and its OK button. Each candidate sat behind a debug-only environment variable.
The test and the candidates are on the local branch `agent/discovery/uterm-080-spike`, as the seed of the regression
test.

| Change | Query before the dialog | Query while the page waits |
|---|---|---|
| None | 0.11 s | never returned; the test's 1 minute allowance ended it |
| The web view marked as not an element | 0.08 s | never returned |
| `BrowserView.accessibilityChildren` leaves out the web view while the card shows | 0.11 s | 0.165 s, card and OK found |
| The web view hidden while the card shows | 0.09 s | 0.162 s, card and OK found |

- The cause is confirmed. The web view in the accessibility tree is what stalls the snapshot.
- The existing pause-card UI test, `testAPausedPageShowsACardAndResumeClearsIt`, passed locally. Its queries for
  `browser-paused`, `browser-paused-resume`, and `browser-paused-controller` answered while the page was paused in the
  debugger, each within about 0.4 s. So a debugger pause does not stall the snapshot the way a dialog does.
- A page dialog while the page is fullscreen ends fullscreen at once, per UTERM-078's probe. The card then shows in the
  pane, never over a fullscreen page.
- `syncDialog` has 10 call sites in 9 functions, not 11. `BrowserApplet.close()` also hides the card directly, without
  `syncDialog`.

## Design Decisions (Settled)

None yet.

## Design Decisions (Open)

### Which API removes the page from the tree?

- Hide the web view with the accessibility API. Marking it as not an element may pass its children up, so WebKit's web area may stay in the tree.
- Override `accessibilityChildren` on the web view, or on `BrowserView`, to return the card alone while it shows.
- Hide the web view itself. This changes what the pane draws, and a sighted user would no longer see the page under the scrim.

Checked 2026-12-15: the first candidate stalls like no change. The second and third both answer in about 0.16 s. The
third changes what the pane draws.

### Does the debugger pause view count?

`BrowserTab.holdsDialog` already groups a debugger pause with a dialog, and the pause view covers the page the same way.

- Cover only the dialog card. Plain behavior.
- Cover the pause view too. The error page is not covered, since a page under it is not waiting.

Checked 2026-12-15: a debugger pause does not stall a query, per the pause-card UI test above. The pause view shows in
two modes. `.paused` covers a paused page, and `.stopped` covers a debugger that could not confirm a resume.
`holdsDialog` groups only `.paused` with a dialog.

### Is the rule "card showing" or "process blocked"?

- Derive it from what `BrowserView` shows. The page leaves the tree while the card shows, whatever the process does. A pop-up that shares its opener's process and waits on the opener's `alert()` shows no card, so it still stalls.
- Derive it from the process. This covers the pop-up. It needs a signal for a blocked process, which WebKit may not give.

Checked 2026-12-15: WebKit's public API gives no signal for a blocked process. The host does keep each pop-up's opener,
as a weak `opener` on `BrowserTab`, and `PageDialogs` can tell whether a tab holds a dialog. So the host could know that
a pop-up's opener waits, without WebKit. A pop-up adopts the configuration WebKit hands it for its opener. Only code
comments say the two share a content process. One says a pause of an opener stopped its pop-up's timers. No test or
probe shows an opener's `alert()` blocking a pop-up.

## Risks

- **The cause is wrong** — likelihood: low, impact: high. Hiding the page would then remove it from VoiceOver while the stall stays. Mitigation: the 2026-12-15 spike confirmed the cause. Leaving the web view out of the tree made the query answer.
- **A flag set in `syncDialog` goes stale** — likelihood: medium, impact: medium. `syncDialog` has 10 call sites, `BrowserApplet.close()` hides the card without it, and the selected web view is swapped in through `show(page:)`. Mitigation: derive the hidden state from what `BrowserView` shows.

## Milestones

### M1: The card answers while the page waits

**Status:** NOT STARTED

Milestones wait for the open questions above.

- A UI test waits for the card and then queries `browser-dialog-controller` while the page waits in `confirm()`. It hangs today.

## Decision Log

- 2026-12-10: Drafted from the bug file after a triage run. The user chose to open a proposal over fixing it now.
- 2026-12-15 (discovery run): A UI spike confirmed the cause and timed each candidate. The results are under "Facts
  checked on 2026-12-15". M1 was "Confirm the cause", a design spike, which is not a milestone. The spike did that
  work, so M1 now carries the fix's regression test only. Its check "The result says whether the web view's absence
  from the tree is enough" is answered and removed. Correction of fact: the risk said "`syncDialog` has 11 callers";
  it has 10 call sites. No decision was made.

## References

- `spec/bugs/20261206-accessibility-stalls-while-a-page-waits-in-a-dialog.md`
