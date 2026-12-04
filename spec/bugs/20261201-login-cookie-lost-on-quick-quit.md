# A site's login can be lost when the user quits right after signing in

**Status:** fixed 2026-12-04
**Fixed:** 2026-12-04
**Observed:** 2026-12-01, in two CI runs of `BrowserPageUITests.testASiteLoginSurvivesAQuitAndARelaunch`
**Validation:** the suspected cause is supported, not confirmed. The UI test's failure is not reproduced locally. It
failed three times in CI and passed alone locally and on the reruns. A package probe on macOS 26.7.3 set a persistent
cookie in a fresh store and found no cookie file on disk. After the private flush, the file held the cookie. That shows
WebKit delays the write. It does not show the delay caused the CI failures. Why every sighting followed the same test is
still unexplained.
**Triaged:** 2026-12-04 (not reproducible locally; see investigation notes)

## Observed

The test signs in, loads `/account` with the cookie, quits with Cmd-Q, and relaunches. In two CI runs the restored pane
asked for `/account` with no cookie, so the login did not survive the relaunch. The fixture's cookie is persistent,
with `Max-Age=900`. Both runs were in shard 0, where the test ran second. Neither PR touched the browser.

A third CI run failed the same way on 2026-12-04, in shard 0 of #162, again second in its shard. That PR does not
change the browser's store or the app's quit. A fourth failed the same way the same day, in shard 0 of #166, which
changes only a script host test. A fifth followed in shard 0 of #167, which changes only a window kit test. A sixth came in shard 0 of
#172, which changes only the UI-test input recorder. Each
failure followed
`testARealClickOnALinkToAnotherAppAsksAndCancelOpensNothing`, so that test's state may be part of the cause.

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

## Investigation Notes

Triaged 2026-12-04, before the fix below.

- The test passed alone on the current build. It ran in 9.9 s.
- It also passed run second after `testARealClickOnALinkToAnotherAppAsksAndCancelOpensNothing`, the order of the CI failures. Both tests passed in 19.2 s.
- Two local passes do not settle a race. The CI failures were one in several runs.
- `applicationShouldTerminate` in `App/AppDelegate.swift` holds the quit only for `windowSet.shouldQuit()`. No code asks WebKit to write its cookie store. A search of `App` and `Packages/UnitermKit/Sources` found no flush or cookie store call.
- That fits the suspected cause. It does not prove it. The cause is still untraced.
- Not tried: a `-run-tests-until-failure` loop, and logging the network process's cookie writes against the quit. Both need many runs.

## Fix note

The fix takes the first option. A confirmed quit now waits for WebKit to write the browser's cookies before it replies
to `applicationShouldTerminate`.

- BrowserInspector calls `-[WKHTTPCookieStore _flushCookiesToDiskWithCompletionHandler:]`. The call checks the
  selector's name and encoding, `v24@0:8@?16`, and turns itself off when either differs.
- The call does not wait on the compatibility record, like the content process read. The record names one local build,
  and CI's runners are not on it. A record-gated write would be off exactly where the test fails.
- The wait is bounded at 2 seconds. A write takes milliseconds. A dead network process never answers, and a longer
  quit reads as a hang. Past the bound, or on a macOS without the call, the quit goes on and the app logs a warning.
- Only the browser's own persistent store is written. A UI test's in-memory store is skipped.

Package tests pin the fix. One writes a real cookie and finds it in WebKit's cookie file once the write returns. Others
drive the bound with a manual clock. The UI test's CI failure was never reproduced locally. So the fix is confirmed
only when `testASiteLoginSurvivesAQuitAndARelaunch` stays green in CI. Reopen this bug on its next CI failure.
