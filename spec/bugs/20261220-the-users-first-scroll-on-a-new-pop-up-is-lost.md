# The user's first scroll on a newly opened pop-up may be lost

**Status:** open
**Validation:** not confirmed; seen only in UI tests in the VM, where XCUITest drives the pointer

## Observed

In UI tests on 2026-12-20, a wheel sent with XCUITest to a freshly opened browser pop-up, before any click reached it, did
not reach the page in 6 of 6 tries. That held whether the page waited in a dialog or not. In the run that watched for it,
the page saw no pointer move either. After a click on the pop-up, the same wheel arrived every time, 9 of 9.

## Cause

Unknown. A program's scroll sent before the page commits its first frame is dropped by WebKit, which `BrowserInputTests`
documents. These wheels came after the page had loaded, so that may not be the whole story. It may also be how XCUITest
moves the pointer in the VM, and not something a person's mouse would show.

## Repro

1. Open a pop-up from a page with `window.open`, and select it.
2. Without clicking in it, scroll over the page with a real mouse or trackpad.
3. Expected: the page scrolls. Seen in the VM: no wheel event reaches the page.

## Fix

First check by hand on real hardware whether a person's scroll is lost. If it is not, this is a fact about XCUITest in the
VM, and it belongs in a test's doc comment, not in a bug.
