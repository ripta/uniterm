# A site's login can be lost when the user quits right after signing in

**Status:** open, not confirmed
**Observed:** 2026-12-01, in two CI runs of `BrowserPageUITests.testASiteLoginSurvivesAQuitAndARelaunch`
**Validation:** not confirmed. It failed twice in CI and passed alone locally and on both reruns.

## Observed

The test signs in, loads `/account` with the cookie, quits with Cmd-Q, and relaunches. In two CI runs the restored pane
asked for `/account` with no cookie, so the login did not survive the relaunch. The fixture's cookie is persistent,
with `Max-Age=900`. Both runs were in shard 0, where the test ran second. Neither PR touched the browser.

## Suspected cause

Not traced. The app does nothing at quit to make sure WebKit has written its cookie store. WebKit's network process
writes cookies to disk on its own schedule. If the app exits before that write, a cookie set moments earlier is lost.
A real user who quits right after signing in would then be signed out on the next launch.

## Options

- Hold the quit until the cookie store is written. The app answers `applicationShouldTerminate` with
  `.terminateLater`, asks WebKit to write its cookies, and replies once that finishes or a short bound runs out. A
  public `WKHTTPCookieStore` call has no flush. A flush needs private WebKit API, which must stay behind the
  BrowserInspector boundary, or a round trip such as `getAllCookies` that may not force a write.
- Accept the loss as WebKit's behavior, close this as won't fix, and make the test wait for the write before it quits.
  That drops the guarantee the test names.

## Next step

Confirm the cause. Run the test alone in a loop with `-run-tests-until-failure`, and log the network process's cookie
writes against the quit's timestamp.
