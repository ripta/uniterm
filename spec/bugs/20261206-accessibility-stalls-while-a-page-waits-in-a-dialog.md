# Accessibility queries stall while a browser page waits in its own dialog

**Status:** open
**Estimate:** small if hiding the page fixes it; one decision, what VoiceOver should reach while the card shows.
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
