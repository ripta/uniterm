# A reopened inspector window is read as the user's on a slow machine

**Status:** open
**Estimate:** medium; the design call is made, and a probe of WebKit's frontend reload comes first (see "Fix")
**Observed:** 2026-12-06, in two CI `package` runs of #201

## Observed

Three package tests failed across two runs of the same head, each with a connect refused because the user's Web
Inspector was open:

- `InspectorContractTests.testASecondConnectDuringTheCloseOfAReopenedWindowFindsTheConnectionBusy`
- `InspectorContractTests.testAWindowRightAfterTheHostsOwnCloseIsClosedAgainAndTheConnectGoesOn`
- `BrowserConsoleTests.testManyRestartsAllComeBackReadyAndEveryStopRestoresTheExtras`, with restart 4 stopped for the
  reason `user-inspector`

The full `make test-package` on the same head passed locally. The entry in `spec/flaky-tests.md` holds the details.

## Cause

`InspectorConnection.closeReopenedFrontend` cannot tell a window WebKit shows again from one the user opened, so it
goes by time. A window seen within two `closeSettle` periods of the host's own close, 500 ms at the default, counts
as the host's. The time is read with `Date()`, not the connection's injected clock.

WebKit reloads a view's reused frontend after a close, and the window can appear when that reload finishes. On a
loaded machine that takes longer than 500 ms. The window then reads as the user's, and the connect is refused. A user
on a slow or busy Mac would see the same refusal.

The cause is not reproduced. Every failure fits it.

## Fix

The user chose on 2026-12-06 to replace the time window with WebKit's own signal. The host watches the reload of the
reused frontend that its own close starts, and a window that this reload shows counts as the host's, however late it
comes. A window that appears with no such reload pending stays the user's.

First, probe what WebKit offers: whether the frontend view's navigation, or a private inspector callback, marks the
reload's start and end in a way the host can observe. Then force the late reopen in a test by delaying that reload,
rather than by loading the CPU.

A longer time window is not a fix. It only moves the race.
