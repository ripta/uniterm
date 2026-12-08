# Accessibility queries stall while a browser page waits in its own dialog

**Status:** open
**Estimate:** medium; two non-trivial decisions: whether the debugger pause view is covered too, and whether the page
leaves the tree while a card shows or while its process is blocked. Both wait on a UI test that confirms the cause.
Triage judged the fix trivial, and the 2026-12-07 sweep's critic disputed it (see "Sweep critique").
**Observed:** 2026-12-06, in two UI test runs that read a page dialog's card
**Validation:** not confirmed. Two UI tests hung at the same point, and the run's logs fit this cause. No other cause
was ruled out, and VoiceOver was not tried.

## Observed

A page called `confirm()` in a browser pane, and uniterm showed its dialog card over the page. The UI test then asked
whether the card's note existed. The XCTest runner logged that it was fetching a snapshot from testmanagerd, with a
65-second wait. Nothing came back before the test's 1-minute allowance ended it. The Light and Dark runs stopped at
the same query.

The app's log shows the browser pane took the keyboard about a second before that query. So the page was already
waiting in `confirm()`.

## Likely cause

`BrowserView.show(page:)` near line 194 adds the web view, then puts the dialog card above it near line 216. The web
view stays in the accessibility tree under the card. While the page waits in its dialog, its web content process does
not answer. A snapshot of the app asks the web view for its tree, and that ask does not return.

VoiceOver reads the same tree, so it may stall on the same pane.

## Fix

While the card shows, hide the web view from accessibility, and show it again when the dialog ends. The card then
answers alone, and a UI test can read the controller's note again.

## Repro

Run `BrowserRemoteUITests/testADialogInAControllersTabShowsTheControllerNoteLight` as it stood in "Add UI tests for
the hand-check reviews and the checks a test can read". It asks for `browser-dialog-controller` while the page waits
in `confirm()`, and it hangs there.

## Triage notes

Triaged 2026-12-07 by reading the code. No run was made. The two UI tests now avoid the query on purpose, so a repro
needs a test that queries the card while the page waits. The doc comment on
`testADialogInAControllersTabShowsTheControllerNoteLight` in `UITests/BrowserRemoteUITests.swift` records the same
stall as a fact.

The code matches the likely cause. `BrowserView.show(page:)` in
`Packages/UnitermKit/Sources/BrowserApplet/BrowserView.swift` keeps the web view in the pane. The dialog card, the
error page, and the pause view are siblings above it. `BrowserApplet.syncDialog(restoringFocus:)` in
`BrowserApplet.swift` shows and hides the card. Nothing in the browser applet hides the web view from accessibility.

Design decision: what accessibility reaches while the card shows. The card is modal, so the page should be out of the
tree while it shows. The keyboard already goes to the card, and a page that waits in `confirm()` cannot answer a
query. This is trivial. Leaving the page reachable is the stall itself.

Files the fix would touch: `BrowserApplet.swift` (`syncDialog`, to set and clear the hidden state on the selected
tab's web view) and `BrowserView.swift` or `PageDialogs.swift` if the state belongs on the view. Plus a UI test and a
package test.

Regression test: a UI test in `BrowserRemoteUITests` that waits for the card and then queries
`browser-dialog-controller`, which hangs for 65 seconds today and must return. A package test in
`BrowserDialogTests` asserts that the web view reports itself hidden from accessibility while the card shows and not
after it ends. That one pins the fix, not the bug. Only the UI test fails for the stall.

Risk to check first: whether the API chosen stops the snapshot from asking the web view. Hiding the view from
accessibility may not be enough if XCTest still walks its children. The UI test settles it. Hiding the view itself
would work but changes what the pane draws, so prefer the accessibility route and fall back only if the test shows it
is not enough.

The error page and the pause view also cover the web view. A page stopped at a debugger pause may stall a snapshot the
same way. Not confirmed.

## Sweep critique

A design critic checked the triage estimate on 2026-12-07 and disputed it.

- The cause is one observation. The doc comment in `BrowserRemoteUITests.swift` near line 509 came from the same
  2026-12-06 runs as this bug. If the cause is wrong, hiding the page removes it from VoiceOver while sighted users
  still see it through the 70% scrim (`PageDialogs.swift` near line 352), and the stall stays. Run the UI test that
  queries the card while the page waits before choosing a fix.
- The pause view is the same class. `BrowserTab.holdsDialog` already groups a debugger pause with a dialog
  (`BrowserTab.swift` near line 1981), and the pause view covers the page the same way. The error page differs: a page
  under it is not waiting.
- The obvious API may not work. `BrowserView` is an accessibility group. Marking the web view as not an element
  usually passes its children up, so WebKit's web area may stay in the tree. An `accessibilityChildren` override would
  work. Hiding the web view changes what the pane draws.
- A pop-up shares its opener's configuration and likely its content process. A background opener's `alert()` may
  block the selected pop-up, which shows no card. That makes "card showing" and "process blocked" different rules.
- Derive the hidden state from what `BrowserView` shows, not from a flag set in `syncDialog`. `syncDialog` has 11
  callers, and the selected web view is swapped in through `show(page:)`.
