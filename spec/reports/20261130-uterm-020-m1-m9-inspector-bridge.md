# UTERM-020 M1-M9: inspector bridge

Started 2026-11-30, as the only row of a `/work-queue next 1` run. Every commit is in this repo, on `agent/petunia`.
The specs live in this repo, so each milestone's proposal edits ride its commit.

## Run state

- Run base and row base: "Deprioritizing CI-triggered checks that could not be triggered recently".
- The row's dependency, UTERM-019 M6, is DONE.
- No pins. No parallel rows. No held or blocked rows.

| Milestone | Status |
|---|---|
| UTERM-020 M1 | DONE |
| UTERM-020 M2 | DONE |
| UTERM-020 M3 | DONE |
| UTERM-020 M4 | DONE |
| run-script activation fix | DONE |
| UTERM-020 M5 | DONE |
| UTERM-020 M6 | DONE |
| UTERM-020 M7 | DONE |
| UTERM-020 M8 | DONE |
| UTERM-020 M9 | DONE |

The first run blocked M5 through M9 on unbounded ingress. The user ruled on 2026-11-30 that they build on the hidden
bridge, and a second `/work-queue` run, `UTERM-020 M5-M9`, picks them up. Its base is "Record the user's ruling on the
UTERM-020 inspector handoff". It fixes the run-script activation bug first, per the user's decision.

## Rulings and best guesses from the plan

- The user ruled on M1's next step in advance: follow the proof. A working bridge drops M2 and runs M3-M9. A failed
  bridge runs M2. If both routes fail, M3 and M4 run and M5-M9 wait for the user. The Decision Log records it.
- The run does not rebase first. The user never asked for a rebase before a run.
- Browser tabs are not inspectable today, and nothing opens Web Inspector on them. The run adds no user-facing
  inspector entry point. If the bridge needs `isInspectable` on controller tabs, Safari's Develop menu can reach them,
  and that is the user-inspector path the handoff handles.
- The private module is the `BrowserInspector` target. The boundary check is `make check-private-webkit`. The smoke
  target is `make test-webkit-smoke`.
- The new permissions follow `browser-input`: `browser-console`, `browser-network-read`, `browser-network-control`,
  `browser-debug`, `browser-emulation`, and `browser-inspector-raw`. Each lands with the first milestone that uses it.
- The compatibility record ships as a package resource. The smoke target writes the passing tuple for the build that
  ran it.

## Check scope

The project has no suite map. Every milestone runs `make fmt-check`, `make lint`, `make check`, and
`make test-package`, plus `make test-webkit-smoke` from M3 on. M1-M3 run the browser UI classes with
`make test-app-select`. M4-M9 add a permission each, so they run the full `make test-app`.

## UTERM-020 M1

Commit: "Connect a hidden Web Inspector frontend to a tab, and record what it proves".

### Results

Platform: macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3, arm64. Every measurement used a standalone `WKWebView`, not
a `BrowserTab`.

- The hidden frontend connects without a window. It needs the private developer-extras preference, not
  `isInspectable`. Close and a failed connect restore the earlier preference.
- One command, its reply, and one event work: `Runtime.evaluate` and `Console.messageAdded`.
- The frontend runs in its own WebContent process, apart from the app and the inspected page. The check compares the
  `_webProcessIdentifier` of the frontend view and the inspected view with the app's pid.
- The user can still open Web Inspector on the tab. Showing it stops admission first, and cleanup follows.
- Ingress is not bounded. A 16 MiB `Runtime.evaluate` result raised the app's peak footprint by 63 to 80 MB. The
  control, which builds the same string in the page and returns its length, raised it by about 0.1 MB. No protocol
  flag bounds a `Runtime.evaluate` result. Bulk results stay off.
- The frontend enables Console, Debugger, and Heap itself at connect, before any adapter command. Their page data
  reaches the app process whatever the adapter admits. The adapter forwards only the validated page target's events.
- Admission allows only `Console.getLoggingChannels` and the `Console.messageAdded` event. Every other method is
  refused before it is sent, in the host and in the frontend.
- The frontend registers 238 commands and 110 events with shallow metadata. A mismatch fails connect.

### The ruling

Per the user's advance ruling, M2 is dropped only when all three proofs hold. Ingress failed, so M2 runs. The
frontend's own domains carry page data into the app at connect. Any inspector-backed feature therefore crosses the
app unbounded, which the proposal forbids under "Native private-call failures" and "Response bodies". Unless M2 finds
a route that bounds it, the ruling's "both routes fail" branch applies: M3 and M4 run, and M5-M9 wait for the user.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check`: pass.
- `make test-package`: 4362 tests, 10 skipped, 0 failures, 474 s.
- The coordinator re-ran `BrowserInspectorTests`: 34 tests, 0 failures, 8.6 s. The implementer reported 38, which
  was a miscount.
- The coordinator ran `make test-app-select` on `BrowserUITests`, `BrowserRemoteUITests`, `BrowserPageUITests`, and
  `ControllerRunUITests` before the fix round: 23 tests, 0 failures. The fix round changed only the new module, which
  no app code calls yet.
- The reach check found a reach: the module is a trust gate over frontend messages, and it defines an envelope format.
  The project's "Test Scope" rule governs instead of the full-suite step. No app code reaches the module yet, so the
  UI run was not widened. CI runs the full UI suite on the PR.
- Test cost: 6 new classes, 34 tests in about 9 s. The ingress test allocates 16 MiB twice in real WebKit. Its doc
  comment says why no cheaper layer can prove it.

### Best guesses

- `end()` keeps the hidden frontend connected, and `close()` closes it. WebKit reuses a closed frontend view with its
  stale document, which lost a reinstalled bridge.
- A frontend reload ends the session as `frontendGone`.
- Bridge protocol ids start at two billion, so they cannot collide with the frontend's own.
- The forward limit is 16 KiB per message, counted in UTF-8 bytes.
- Handoff cleanup sends no `disable`. A probe showed the frontend does not re-enable a domain on show, so disabling
  Console would have broken the user's own inspector.

### Review findings

- Fixed: a failed connect left the frontend attached with the wrong end reason. The replacement-target test passed
  without exercising a replacement. The ingress test asserted nothing. Test-only seams sat in production code. The
  proposal had stale ADR-09 citations, now ADR-14, and too little on how the process check was measured. The
  developer-extras preference was never restored. Comments packed several ideas together.
- Fixed after the trace confirmed it: handoff disabled domains the user's inspector needs. A cancelled or timed-out
  command held its slot. The frontend counted the limit in UTF-16 units.
- Fixed from the ADR check (ADR-07, plausible): `send` admitted methods that return page data unbounded. Admission is
  now an explicit list.
- Diagnosis unresolved: the cleanup race after a handoff did not reproduce, since its order depends on scheduling. The
  fix stays because the code allowed it. The claim that reload cleanup ends as `cleanupFailed` did not reproduce, and
  the session ends as `frontendGone`.
- Left for the user: the amendment to "Effective target scope" narrows the guarantee. The frontend enables its own
  domains before any adapter command can be gated.

### ADR candidates

None recorded. The ingress invariant belongs to the pending decision on M5-M9. It is not a separate ADR.

## UTERM-020 M2

Commit: "Record that the remote-inspector route refuses uniterm".

### Results

- The route does not connect. `webinspectord` refuses a debugger connection without the Apple-only entitlement
  `com.apple.private.webinspector.remote-inspection-debugger`. The daemon's log names the probe's pid and says it
  "did not have entitlement".
- An ad-hoc signed probe that claimed the entitlement was killed at launch. The kernel log shows an AMFI kill, but
  its wording does not name the entitlement. So the cause stays unconfirmed.
- The closure rests on one ad-hoc signed probe. Developer ID, provisioning profiles, and SIP or AMFI settings were not
  tried.
- The remote frontend's API passes each message as one whole string through the host. That reading comes from the
  API shape, not a measurement, since no backend could run.
- No module code was added. The probes and their saved output are in the session scratchpad.

### The ruling

The hidden bridge connected but failed the bounded-ingress condition, and this route does not connect. So the
ruling's "both routes fail" branch applies. M3 and M4 run. M5 through M9 wait for the user's decision.

### Checks

`make fmt-check`, `make lint`, `make check`, `make test-package` (4362 tests, 0 failures), and `proposals.py check`
all passed before the review fixes. The fixes touched only the proposal, and `make fmt-check`, `make check`, and
`proposals.py check` passed again. No UI classes ran, since no code changed.

### Review findings

- Fixed: the first draft reworded "Fallback order" item 2. The user set that order, so the wording went back, and the
  result lives in As built and the Decision Log.
- Fixed: claims broader than the evidence, such as "no entitlement grants it to a third party". As built now claims
  only what was measured.
- Fixed: the probes' output was not saved. It is now, and the kill was read from the kernel log.
- Fixed: the references implied the headers were read. They say the runtime method list matched.
- Kept: M2's text now describes a recorded proof, and its check "the user rules on the next step" names the user's
  advance ruling. The Decision Log quotes the earlier text.

## UTERM-020 M3

Commit: "Hold private WebKit behind one module, a build record, and a boundary check".

### What was built

- `make check-private-webkit` fails when code outside `BrowserInspector` reaches private WebKit API. It runs in
  `build` and `check`, and has a self-test case for each shape it catches. It scans Swift, C, and Objective-C
  sources. Only the pinned Janet amalgamation and two test files are exempt, by path.
- The `_webProcessIdentifier` reads in the browser applet and the app's test hook now go through the module. Hang
  recovery's read stays gated on name and type encoding only. It is not a capability offered to scripts.
- A startup probe reports each private capability's availability from lookups alone. A bundled compatibility record,
  keyed by macOS build, WebKit version, architecture, and adapter revision, gates every capability. An unknown tuple,
  a stale revision, or a failed prerequisite keeps a capability off. Inspector-backed capabilities are off in code,
  because host ingress is unbounded.
- The adapter revision hashes the selector table, the bridge script, the admission and schema tables, and a digest of
  the module's own sources. A unit test fails when the committed digest drifts, which forces a smoke run.
- `make test-webkit-smoke` runs the behavioral tests in the xctest host and writes the record. The four direct
  capabilities are recorded `unproven` until M4 adds their drivers.
- Readiness fixes: a late validation can no longer ready a replacement session, a revalidation mismatch ends the
  session, and closed recursive schemas validate every admitted reply and event before delivery.
- The record is read only from the app's own resources, never from the folder that holds the app.

### Checks

- `make fmt-check`, `make lint`, `make check`, `make test-webkit-smoke`, and `proposals.py check`: pass.
- `make test-package`: 4416 tests, 10 skipped, 0 failures, 477 s.
- The coordinator re-ran `make check-private-webkit` and 88 inspector and capability tests after the fix round: pass.
- The coordinator built the app and ran the four browser UI classes before the fix round: 23 tests, 0 failures. The
  fix round changed one App comment. `UnitermKit_BrowserInspector.bundle` ships in the app's resources.
- The reach check is the same as M1's: the module is a trust boundary. The project's "Test Scope" rule governs, and no
  script-visible behavior changed, so the full UI suite was not run.
- Test cost: 54 new package test methods. The schema, capability, and probe classes run in milliseconds. The readiness
  class takes about 3 s with real web views.

### Best guesses

- The capabilities reply gains no `unavailable` field, which would add to UTERM-019's reply.
- The direct capabilities ship as `unproven`, which keeps them off, until M4's drivers record a pass.
- Tests reach the connection through an internal link factory, not hooks in production code.
- The digest covers the module's sources only. Call sites in other modules are not covered, and As built says so.

### Review findings

- Fixed (confirmed): the boundary check missed `Selector("_x")`, `#selector`, `@objc` protocol declarations,
  `setValue(forKey:)`, `value(forKeyPath:)`, and the runtime method calls. It scanned only Swift.
- Fixed (user's decision): the first draft reworded "Untested macOS builds", which the user kept at the 2026-11-11
  gate. The text went back. As built explains that the xctest host is the disposable test app, and that hang
  recovery's read is not a script capability. The M3 bullet rewording went back too.
- Fixed after the trace confirmed it: the revision did not cover the adapter's Swift code. The record listed "bounded
  host ingress" as a passing prerequisite, which was false. The record was searched for in the folder that holds the
  app.
- Fixed: a test that compared a function with its own wrapper was retired. Tautological revision checks were replaced.
  Unbounded spin loops now fail after 30 s.
- Known limit, recorded in As built: a page can end its own inspector session by logging a value outside the closed
  schema. "Protocol drift" asks for that invalidation, and no script reaches the inspector today.

## UTERM-020 M4

Commit: "Give controller tabs resource loads, gesture scripts, and device scale".

### What was built

- `watch-resource-loads` reports each completed load of a controller tab as a `resource-loaded` event: URL, method,
  type, status, MIME type, cache, error, and frame. It carries no headers and no bodies. It is opt-in per tab, behind
  a new `browser-network-read` permission at edition 0.
- `run-gesture-script` runs main-frame script with user activation. It needs browser script and browser input.
  Browser input moved to edition 2, so an older approval asks again.
- `set-device-scale` overrides one tab's device scale, behind a new `browser-emulation` permission at edition 0.
- `set-timezone` is refused as `unsupported-capability`. The process-pool route failed its isolation test, because
  a pop-up inherits its opener's zone. The per-target protocol route was not tried, since the inspector is off.
- Every setting ends at run end, revoke, ownership loss, and close. None is saved in the layout. Pop-ups are never
  watched or scaled.
- The smoke drivers record `pass` for resource loads, gesture script, and device scale on this build, and `fail` for
  timezone.

### Found along the way

- WebKit's public `evaluateJavaScript` and `callAsyncJavaScript` already grant user activation on this build. So
  UTERM-019's `run-script` lets a page open a pop-up with browser script alone. Filed as
  `spec/bugs/20261130-run-script-grants-user-activation.md`, in "File a bug: a controller's run-script grants the
  page user activation". It needs the user's design call. M4's gesture check is half met as a result: gesture script
  opens a pop-up, but so does plain `run-script`.
- UTERM-019 gave browser input as edition 1. It now carries a "Superseded in part by UTERM-020" log entry for
  edition 2. Its text is otherwise unchanged.

### Checks

- `make fmt-check`, `make lint`, `make check`, `make update-adapter-digest` with `make test-webkit-smoke`, and
  `proposals.py check`: pass.
- `make test-package`: 4445 tests, 10 skipped, 0 failures.
- The coordinator re-ran `make check` and 91 tests in `BrowserDirectTests`, `ScriptLintTests`,
  `PrivateCapabilityTests`, and `ControllerReviewTextTests`: pass.
- The full UI suite did not run. Three `make test-app` runs, at 03:36, 03:37, and 04:05, each ended with "Timed out
  while enabling automation mode" before any test ran. The app compiled each time. CI runs the full UI suite on the
  PR, and the final review tries it again.
- The reach check: M4 adds two permissions and changes a third, which reaches access boundaries. The full UI suite
  was the planned scope, and it could not run.
- Test cost: 22 new package test methods. `BrowserDirectTests` takes about 2 s with real web views.

### Best guesses

- Resource loads are opt-in, so always-on loads cannot evict navigation events. They sit under browser network read,
  since "Permissions" puts request observation there.
- Gesture script needs both browser script and browser input. Without browser script, an input-only controller could
  run any script.
- One command per capability, since a schema names one capability.
- Browser emulation's text names device scale only, while timezone is off.
- `BrowserServices` carries an injectable private-capability report, so tests never read the bundled record.

### Review findings

- Fixed (confirmed): the script lint flagged the two new permissions as unused when their helpers were called.
- Fixed after the trace confirmed it: WebKit's resource-load frame is a `_WKFrameHandle`, not a `WKFrameInfo`. So
  every load reported `main: false` and no frame. Loads now name their frame by the ID `list-frames` gives.
- Fixed: the timezone wording claimed no route passes. It now names the route that failed and the one not tried.
- Fixed: a failed scale clear at run end was swallowed, and is now logged. Tests now cover the revoke path, and no
  loads after the run ends.
- Fixed: the docs did not list `resource-loaded` under events, or say that a watched tab shares the run's event
  budget.

## Final review

The final review covered this run's five commits, and it was also the run's ADR review. Another session's commits on
UTERM-075, UTERM-076, and ideas sit in the same range, and were left out. Commit: "Restore two kept UTERM-020
decisions, and confirm the run-script activation bug".

### Findings

- Fixed (user's decision): M1 had reworded two decisions the user kept at the 2026-11-11 gate, "Web Inspector on a
  controller tab" and "Effective target scope". Both are restored. Each now carries a `**Pending override:**` line
  with the measured fact and the run's recommended wording, which awaits the user's answer. `proposals.py check`
  reports the two pending overrides on an accepted proposal. That is expected until the user answers.
- Fixed: the claim that `run-script` grants user activation rested on WebKit's public calls. A throwaway package test
  then drove `run-script` itself with browser script alone, and a pop-up opened. The bug file now says it was
  reproduced through `run-script`. The test was deleted, since it asserts the bug.
- Fixed: a stale best-guess line said UTERM-020 does not edit UTERM-019, the `**Updated:**` header, and an overlong
  line.
- No code defect turned up. The final ADR check found no blocking conflict. Its advisory on ADR-14 P10 is met, since
  browser input's edition bump makes older approvals ask again. No ADR file changed.

### Checks

- `make fmt-check` and `make check`: pass. No Swift changed in the fix round.
- The full UI suite never ran in this run. A fourth `make test-app` at 04:08 timed out the same way, "Timed out while
  enabling automation mode", before any test ran. CI runs it on the PR. Before then, run `make test-app` once by hand.
  The classes most at risk are `BrowserUITests`, `BrowserRemoteUITests`, `BrowserPageUITests`, and
  `ControllerRunUITests`, plus the controller review sheet tests, since M4 changed review text.

## The user's rulings after the first run

On 2026-11-30 the user ruled on everything the first run left open. Each ruling is in UTERM-020's Decision Log as
decided by the user, or in the bug file.

- "Web Inspector on a controller tab" and "Effective target scope" take the wording the run recommended. No pending
  override is left.
- M5 through M9 build on the hidden bridge. WebKit's relay counts as unbounded ingress. uniterm bounds what it keeps
  and forwards, and bulk calls get explicit size limits.
- The run-script activation bug is fixed with the private no-gesture call where the record covers the build, and a
  browser-input requirement elsewhere.
- The full UI suite ran once on the first run's work, at 10:56: `caffeinate -dimsu make test-app` exited 0 in 31
  minutes. No new crash report appeared.

## Second run: run-script activation fix

### What was built

- Where the gesture capability passes, `run-script` starts its async function through the private evaluate with the
  gesture flag false. That call cannot await a promise: an async expression fails with WKError 5, "unsupported type".
  So the outcome parks behind a random, non-configurable, non-writable `window` property that answers only a per-run
  secret. Later gesture-off evaluates poll it, 5 ms for 20 reads and then 40 ms. Only a primitive string counts as an
  outcome.
- The source sits outside the machinery's scope, so it sees no machinery names. Arguments are JS literals built from
  JSON values.
- Polling stops when the handle is discarded, the run ends, the grant ends, the tab closes, or the view is replaced.
- Where the capability does not pass, `run-script` refuses with `permission-missing` unless the caller holds browser
  input. Browser script's review text and `docs/scripting.md` say so.
- `callSiteRevision` moved to 2, since the evaluate now passes a frame. The smoke drivers gained a subframe call and a
  parked run read by later calls. Both opened no window. The record was rewritten by `make test-webkit-smoke`.
- The bug file and its index row are deleted. The bug's story is in the fix commit's body.

### Found along the way

- WebKit crashed with SIGSEGV in `resetStateAfterProcessTermination` when a pending private evaluate kept its
  `WKWebView` alive across a content-process kill and a view replacement. The run now holds the view weakly. Confirmed
  by a crash report and a before-and-after test. It is a hazard for any later private call that holds a view.
- WebKit's public `callAsyncJavaScript` reports exception line 0 for every exception on this build. The private route
  matches it.

### Checks

- Regression test `testRunScriptWithoutInputOpensNoPopUp` failed on the unfixed code: the tab count went from 2 to 3.
  It passes after the fix.
- Implementer: `make fmt-check`, `make lint`, `make check`, `caffeinate -dimsu make test-package` (4450 tests),
  `make test-webkit-smoke`, `make build`, and `build-for-testing`. All exited 0.
- Coordinator: `swift test --filter 'BrowserDirectTests|BrowserScriptTests|BrowserScriptPublicRouteTests'`, 80 tests,
  0 failures.
- Coordinator: full `caffeinate -dimsu make test-app`. See below.
- Scope as planned: the change reaches an access boundary, so the full UI suite runs. Nothing widened.

### Best guesses

- Polling is the completion channel. A message handler in a uniterm-owned world would help only isolated-world runs,
  which a page cannot reach anyway. A page-world run must hand its result to something the page can see.
- Residual exposure in the page world: the page can see the random property name. It cannot read or forge an outcome.
  A page that patched a builtin before the run can still watch the script run, as it could under WebKit's own call.
- Cancel cannot delete the non-configurable property, so it empties the closure. One inert property stays until the
  document goes.
- The refusal reuses `permission-missing`, as `run-gesture-script` does.
- `BrowserServices.testing()` defaults to the gesture capability available. A subclass,
  `BrowserScriptPublicRouteTests`, reruns every script test on the public route.

### Review findings

- Fixed: the parked property was configurable and enumerable-only hidden, so a page-world script could read, delete,
  or forge an outcome, and hand WebKit a page-built object to convert.
- Fixed: the source shared a scope with the machinery's variables, so `return name` returned the run name.
- Fixed: polling never stopped when a run ended.
- Fixed: the adapter revision was not bumped for the new frame argument, and the smoke drivers did not cover it.
- Traced and fixed: error line numbers. Both routes now report line 0, as WebKit's own call does.
- Fixed: the public route lost its coverage when the test default changed.
- Fixed: the bug file and the proposal text.
- ADR check: no conflict. ADR-14 P8 and P10, ADR-07, and ADR-08 are consistent.
- Left alone: the user-decided M5-M9 entry says "the public `evaluateJavaScript` that `run-script` already uses". That
  was true when measured, and it is the user's wording.
- Left alone: another session's edit to `spec/proposals/UTERM-076-a-controllers-menu-bar-icon-and-menu.md`.

## UTERM-020 M5

### What was built

- A `browser-console` permission at edition 0, through the descriptor, the reader, the policy file, the consent and
  review text, the window mapping, the lint, and the Janet helper. A `watch-console` command opts one tab in at a
  time. A program may watch at most 4 tabs.
- The probe's ingress gate is now a set of capabilities the 2026-11-30 ruling allows over WebKit's relay. M5 adds the
  connection and the console. Bulk results stay off. Network, debugging, and raw stay off for ingress.
- `ConsoleWatch` in the private module turns the frontend's Console events into plain entries. Event kinds are
  `console-message`, `uncaught-exception`, and `console-watch`, which carries ready, lost, and stopped.
- An uncaught error or unhandled rejection is a `Console.messageAdded` with source `javascript` and level `error`.
  This frontend sends no exception event.
- Only dedicated workers the page starts after the watch begins are reported. Shared and service workers never reach
  the page target.
- The bridge keeps the newest events under its rate limit: a burst of 256, then 200 a second, with a queue of 64
  events or 64 KiB that evicts and counts its oldest. Worker start and end reports share that bucket. Losses reach the
  reader as `console-watch` lost events with a running total.
- A waiting `next-events` rechecks the caller's permissions when it answers.

### Found along the way

- WebKit's relay delivered about 87 percent of a 3,000-line tight-loop flood in one probe, and all of it in another.
  That loss is WebKit's, and no count covers it. The smoke check asserts kept plus counted never exceeds what the page
  logged.
- A watch restarted on the same view failed with `connect-failed`, "the frontend reloaded". WebKit hands back the old
  frontend view still showing its old document. A per-view memory of the last frontend now makes the new connection
  wait for the fresh load. The new-owner test failed on the unfixed code.

### Checks

- Implementer, final round: `make fmt-check`, `make lint`, `make check`, `caffeinate -dimsu make test-package` (4522
  tests, 0 failures), `make update-adapter-digest` then `make test-webkit-smoke`, `make build`, and
  `build-for-testing`. All passed. `proposals.py check` is clean.
- Each worker gate was removed by hand, and a test failed each time. The newest-kept queue and the worker post rate
  were checked the same way.
- Coordinator: `swift test --filter 'Console|BrowserEventHubTests|PrivateCapabilityTests|InspectorContractTests'`,
  100 tests, 0 failures. Full `caffeinate -dimsu make test-app`: exit 0 in 30 minutes.
- Scope as planned. A new permission reaches an access boundary, so the full UI suite runs.

### Restart

The first implementer stalled in the fix round. Its `cg_run` of a scratch mutation script waited 50 minutes on a
permission prompt nobody answered. A nudge could not reach it. It was stopped, and a fresh implementer finished the
fixes from the tree. The script never ran, and no source was left mutated.

### Best guesses

All are in UTERM-020's Decision Log, under "M5 best guesses (work-queue best guess)".

- Repeat-count updates are counted as lost, not forwarded, since an update names no message and a stored event cannot
  change.
- Field caps: text 1,024 bytes, 8 arguments of 256 bytes, 4 stack frames, addresses 2,048 bytes. A report past 16 KiB
  arrives as its size only. Network-source console messages are dropped uncounted, since load addresses are network
  read's.
- A page logging a value outside the closed schemas ends its own watch as `invalid-message`, per "Protocol drift".
- A restarted watch waits for the fresh frontend through a per-view memory that applies only while the view shows a
  finished document.

### Review findings

- Fixed: the bridge's rate limit dropped the newest events, against M5's "drops the oldest events and counts them".
- Fixed: no test failed when a worker admission gate was removed.
- Fixed: the developer-extras baseline could be read while the old watch was still closing, and a same-view restart
  failed.
- Fixed: worker start and end posts were not rate limited.
- Fixed: amendment markers and the prior text of the M3 and M4 corrections, a ragged doc comment, sleeps without a
  stated reason, and a lost total that reset on ready.
- Traced, not a bug: the live permission recheck keeps a power allowed once for the call, drops a revoked standing
  power, and can never add a kind.
- ADR check: no conflict. One uncovered decision was named, accepting WebKit's unbounded relay. It is not an ADR
  candidate. It is recorded in UTERM-020's Decision Log as the user's, and it binds only this proposal.

## UTERM-020 M6

### What was built

- Console and network share one hidden inspector per tab, through a new tab session. One feature stopping leaves the
  other running. The user's inspector ends both. A stale handle's stop detaches only its own listener.
- `watch-network` reports each request, response, and finish with capped headers: 32 headers, 64-byte names,
  512-byte values, 4 KiB in all. Request bodies are reduced to a byte count. Each request keeps one opaque reference
  for all its events. The reference is bound to the controller, view, page, and watch.
- `get-response-body` answers with a handle. WebKit returns a body only whole, so uniterm refuses before it asks:
  - when the size is unknown, zero, or reported by a cache;
  - when the load is unfinished;
  - when the size is over the limit.
  The limit is 8 MiB only for a Fetch or XHR with a binary type. Everything else gets 2 MiB. Chunks are 16 KiB. A run
  reserves twice a body's size while it is in flight, within a 32 MiB budget.
- `browser-network-read` moved to edition 1. Its consent and review text names headers with cookies and
  authorization, and the two limits.

### Measurements

Each is `getResponseBody` of an 8 MiB response, in a debug build on macOS 26.7.3, arm64, WebKit 21624.5.1.11.3.

| Body | Relay size | Peak app footprint | Main-actor stall |
| --- | --- | --- | --- |
| ASCII text | 8.0 MiB | +16 to +42 MB | 11 to 21 ms |
| Binary, as base64 | 10.7 MiB | +22 to +48 MB | 9 to 26 ms |
| Control characters | 48 MiB, six times | +185 to +207 MB | 41 to 74 ms |

- A refused body grew the app by 0 KB and sent no command.
- Control-character text costs far more than ASCII, so text takes 2 MiB, about 50 MB at worst.
- A script served as `image/png` comes back as text, while a fetch or XHR comes back as base64. That is why the
  binary limit needs the request type too.
- WebKit's `responseBodyDecodedSize` overstates by whole MiB at random, so the bridge sizes a body from the bytes it
  saw.

### Found along the way

- A restarted watch could reuse the old frontend. WebKit sometimes showed it in a real window after its reload. The
  session then read it as the user's inspector, ended the watch, and left Inspect Element on. The whole browser module
  failed 3 of 5 runs. The fix waits 250 ms after a close before reconnecting, since no close-confirmed signal exists.
  A 12-round restart test failed at round 3, 4, 10, or 11 before, and passes now. The module then passed 5 of 5.
- This is a timing workaround for a race inside private WebKit. A slower machine could need more than 250 ms. If it
  fails again, the restart test is the place it shows.
- WebKit answers no inspector command whose id is past 2^31, with no error. Body command ids stay under it.
- Once, every `getResponseBody` after a navigation timed out. A rerun answered normally. A read that never answers
  holds its transfer slot until the 15 s timeout, then frees it. A test covers this.

### Checks

- Implementer, final round: `make fmt-check`, `make lint`, `make check`, `caffeinate -dimsu make test-package`,
  `make update-adapter-digest` then `make test-webkit-smoke`, `make build`, and `build-for-testing`. All passed.
  `proposals.py check` is clean. `BrowserAppletTests` passed 5 runs in a row.
- Each new gate test failed with its gate removed. The coverage tests for stale references were not
  mutation-checked.
- Coordinator: `make test-app-select` on the five browser and controller UI classes: 34 tests, 0 failures, 4 minutes.
- Scope changed mid-milestone, at the user's word. Fix rounds run only the touched package modules. Each milestone
  runs the touched UI classes. The full UI suite runs once, at the final review.

### Best guesses

All are in UTERM-020's Decision Log, under "M6 best guesses" and its review round.

- The text limit is 2 MiB, from the measurement above.
- Body size comes from the bytes WebKit received, or the larger of its counts for an encoded response.
- A cross-site navigation loses the new document's request and response on the provisional target, so its body
  cannot be read.
- A dedicated worker's loads arrive as page requests with no worker named.
- Throttling is not M6's. See M7.

### Review findings

- Fixed: a mislabeled script could take the binary limit.
- Fixed: a cached or zero size counted as known.
- Fixed: a request straddling a commit got two references.
- Fixed: stale-reference tests lacked a different grant, a target swap, and exact refusal codes.
- Fixed: a stale handle could detach a newer watch.
- Fixed: proposal sentences the 2026-11-30 ruling answers. These were "Native private-call failures", the Risks
  entry, M1's check, the "Isolation" lead, and the "Response bodies" rationale. Each has a marker and quotes its prior
  text in the log. "No bridge call blocks the main thread" was left alone. A sentence after it says the stall is
  WebKit's bounded relay work. "Fallback order" was left as the user wrote it.
- ADR check: no conflict. The stall fits ADR-08's bounded local work. No ADR candidate.

## UTERM-020 M7

### What was built

- A `browser-network-control` permission at edition 0. A controller adds interception rules on its own tab. Each
  intercepted request is continued, changed, mocked, or failed. Commands answer at once, and WebKit's outcome
  arrives as `network-control` events (`rule-ready`, `cache-ready`, `rule-failed`, `answer-failed`, `expired`,
  and others).
- The bridge consumes the intercepts it holds, so the frontend's own handling never continues them first. A miss
  fails open. A host timer on an injected clock continues an unanswered request after 30 seconds. A late answer is
  refused. A 40-second fallback in the frontend covers a lost host timer.
- Cache control is per page. Reset restores the frontend's own cache setting, never `false`.
- Every teardown releases held requests at most once and removes the rules, without replaying a request. The paths
  are stop, revoke, run end, tab close, view replacement, the user's inspector, and a frontend that closes. A refused
  rule removal keeps the rule and is reported.
- Caps:
  - 32 rules of at most 2,048 bytes.
  - 64 held requests.
  - Mock bodies and post data of at most 16 KiB.
  - 16 header edits.
  - Addresses past 2,048 characters are never matched.
- Throttling is a capability that is always unavailable. This WebKit has no `Network.setEmulatedConditions`.
- The hidden frontend has storage of its own. A script that runs before the inspector's own code replaces
  `localStorage` with an in-memory copy and turns `indexedDB` off. The connection is refused if the script did not
  take. WebKit offers no data-store hook for the frontend.
- A page's `debugger;` statement paused a watched tab and showed the inspector in a window. The bridge now turns
  breakpoints off for every session, and reset restores the frontend's setting. M8 must lift this for a debugging
  controller.

### Measurements

- A request is held only once WebKit holds the rule. A request sent right after the add can pass, so `rule-ready`
  marks the moment. After a cross-site swap, requests pass until `reapplied`.
- Each of these was measured not to be held: a dedicated worker's fetch, a pop-up, a sibling view, and a cross-site
  document request. A same-site document request was held.
- A rule `(a+)+$` on a 28-character address stalled the frontend's JS thread for 1.1 seconds. It stalled the page's
  own main thread for 2.7 seconds, because WebKit matches regex rules there too. The address cap does not bound
  this. The docs say so.
- Closing the frontend with a request held released it, with exactly one hit at the server.

### The user's rulings, taken mid-run

- Throttling: unavailable on this WebKit. The checklist, "Permissions", and the reset list are amended. A new
  "Throttling" decision carries a revisit hook.
- The hidden frontend's storage: separate. It is recorded as a new settled decision. The `conflict` refusal against
  the user's Local Overrides is gone. It had leaked one bit of the user's state per probe.
- Asking these mid-run held the coordinator's turn. The user pointed out that the run should have taken its best
  guesses and asked at the end. Later questions wait for the final report.

### Checks

- Implementer, final round:
  - `make fmt-check`, `make lint`, and `make check`
  - `caffeinate -dimsu make test-package`
  - `make update-adapter-digest`, then `make test-webkit-smoke`
  - `make build` and `build-for-testing`
  - `BrowserAppletTests` 3 runs in a row
  All passed. Each gate test failed with its gate removed.
- Coordinator: `make test-app-select` on the five browser and controller UI classes: all passed, 4 minutes.

### Unowned failure

- `WebContentProcessLogStoreTests.testAKillLogsThePidPathAndFailuresButNotAGoneProcess` failed once, in the third
  module run of the first round. It passed alone, in the full suite, and in the fix round's 3 module runs. It reads
  the system log store and shares nothing with M7.
- The same run wrote `~/Library/Logs/DiagnosticReports/xctest-2026-11-30-203310.ips`. That is a SIGABRT with the
  main thread idle in `nanosleep`, which looks like a watchdog kill. The cause is unknown, and it did not recur.

### Review findings

- Fixed: finished interceptions were never forgotten.
- Fixed: a page-chosen address of any length was matched.
- Fixed: a refused rule removal was silent.
- Fixed: cap and teardown tests were missing, the bridge's checks were thinner than the host's, the docs overclaimed
  Local Overrides, a doc comment was wrong, the cross-site window was not documented, and the cache tests slept.
- ADR check: no conflict. The `conflict` refusal's leak under ADR-14 P1 went away with separate storage. One
  candidate is named: hidden-frontend state isolation. Per the bar and the memory on ADR candidates, it is not
  raised.

## UTERM-020 M8

### What was built

- A `browser-debug` permission at edition 0, through every touchpoint. `watch-debugger` starts debugging on a tab
  the controller opened. A controller can then:
  - set breakpoints by URL or URL regex plus line
  - pause, step, and resume
  - evaluate on a frame. The result is primitives only, length-capped before it is sent. A gesture also needs
    browser input.
  - read CSS matched rules for a selector
  - take a profile of at most 5 seconds and 8 MiB
- Heap snapshots refuse as unsupported. Breakpoints carry no conditions or actions.
- A session-level pause guard consumes every `Debugger.paused`. It auto-resumes foreign pauses, and stubs the
  frontend's `bringToFront`. A debugging controller lifts M7's inactive-breakpoint guard. Every teardown restores it.
- A 30-second host deadline recovers a paused page, and a latch then stops a recurring breakpoint from re-pausing it.
  A 40-second frontend fallback covers a lost host timer. A step that never pauses again settles after 2 seconds.
- Debugging is refused for a tab that has a pop-up, or that is one, since a pause stops the pop-up too. A pop-up
  that opens mid-session ends debugging.
- Resets are scoped as network, debug, or all, so ending the debugger leaves network rules alone.
- The pane shows a pause card with Resume and Stop, and a stopped card with Reload. A background paused tab shows a
  `paused` marker. Reload, Back, Forward, or a typed address on a paused tab resumes the page first.

### Found along the way

- The app read no WebKit compatibility record. Every private capability had been off in the running app since M3.
  Xcode lays the package's resource bundle out as `Contents/Resources`, and the reader looked only for SwiftPM's flat
  layout, which the test host uses. All package tests passed throughout. The M8 UI tests were the first to need a
  private capability in the real app. They found it. The reader now checks both layouts. A regression test failed
  before the fix. The fix rides the M8 commit, because its test sits in a file M8 also changes.
- The Pending Requests panel grew past the bottom of the screen for a request that names many powers, so its buttons
  could not be clicked. That is `20261128-pending-request-buttons-fall-off-screen`. Its detail now scrolls, and the
  window is kept inside the screen's visible frame. It is committed on its own. The bug file is narrowed to the
  Controllers window, which has the same shape and has not been seen to overflow.
- A page that runs `debugger;` from its first moment can beat the bridge during connect and show the frontend's
  window. Filed as `20261201-debugger-pause-at-connect-shows-inspector`. It needs a design call, and it predates M8.
- A step that runs to completion left stale state. Queued debug handles never settled when debugging stopped first.
  Each foreign worker pause leaked one callback. All are fixed, each with a test that failed first.

### Measurements

- Profiles of a page recursing 8,000 deep:
  - 386 KB in one run.
  - Refused at 39 million characters in another, with the app growing by 130 MB and a 67 ms main-actor stall.
  - At the 5-second cap, nothing was delivered.
  - A busy page profiled to 22 KB, with an 8 ms stall.
- No protocol option caps profile depth or samples. The proposal now names ADR-08 and ADR-07 under
  "ADR Deviations", with this measured worst case as the stated exposure.
- Pausing an opener stopped its pop-up's timers in every run. A shared worker of the same site kept answering
  another page during a pause, and was never paused. Service workers were not measured.

### Checks

- Implementer:
  - `make fmt-check`, `make lint`, `make check`
  - `caffeinate -dimsu make test-package` (before the reader fix)
  - `make update-adapter-digest`, then `make test-webkit-smoke`
  - `make build`, `build-for-testing`
  - `BrowserAppletTests` 3 runs in a row
  - BrowserInspectorTests and WindowKitTests after the reader fix
  All passed.
- Coordinator:
  - The five browser and controller UI classes. The first run failed on the off-screen panel. The second ran during
    another session's CPU stress test, and was discarded. The third, at normal load, failed on the missing record.
    The implementer's final five-class run passed, with all three pause tests passing for real.
  - I viewed the light, dark, and background-marker screenshots.
  - Full `caffeinate -dimsu make test-package` after the reader fix: exit 0, 10.7 minutes.
- One flake, not chased: `BrowserPageUITests.testReturnOnAFocusedLinkToAnotherAppIsRefusedWithANotice` failed once
  and passed twice.
- `ControllerConsentUITests` failed with an INFINITY menu-click point in two runs. It did not reproduce at normal
  load, and the class passed in the final run. The cause is unexplained.

### Best guesses for the user's ruling at the end

- Heap snapshots are off, since there is no pre-send size bound.
- Profiles are capped at 5 seconds and 8 MiB, after WebKit's relay, which stays unbounded.
- Pane Stop ends every inspector feature on the tab, not only debugging.
- The pause card shows WebKit's raw reason text, such as "PauseOnNextStatement".

### Review findings

- Fixed: queued handles never settled.
- Fixed: a completed step left stale state.
- Fixed: untracked worker pauses were swallowed, and callbacks leaked.
- Fixed: missing test touchpoints.
- Fixed: the stopped card survived user navigation.
- Fixed: profile docs were optimistic, and some lines were overlong.
- ADR check: ADR-08 and ADR-07 were plausible. They are now an explicit deviation with measured exposure. No other
  conflict.

## UTERM-020 M9

### What was built

- A `browser-inspector-raw` permission at edition 0. A controller sends admitted protocol methods to its own tab
  with `send-raw`, which answers with a result handle. It subscribes to admitted events, which land in a raw ring of
  their own.
- A curated table covers every page-target command. 67 of 239 are admitted, and anything absent is refused. The table
  is hashed into the adapter revision. The smoke driver diffs it against the live registry.
- Raw has its own lane, in-flight cap of 4, subscription set, ring, and reset scope. A raw reply that fails
  validation fails only its own call. A flood of 5,000 logs left the typed feature with its own events, and counted
  4,804 raw drops.
- Confinement rules:
  - Contexts are limited to page-world contexts of frames of the main origin.
  - An object, function, or style sheet id must be one the raw session was handed. Nested argument ids are checked
    too.
  - Frames and style sheets of other origins are filtered or refused.
  - uniterm's own content worlds are unreachable.
- Raw page code and page edits also need `browser-script`. A gesture also needs `browser-input`. Cookies,
  navigation, capture, breakpoints, and interception stay refused, including canvas and layer content. The review
  text says what raw reads, what page code can do, and that those effects outlast the run.
- Pane Stop now ends a raw session too.
- The "ADR Deviations" section now covers the raw relay, with M9's measured figures as the stated exposure.

### Measurements

- The page target registers 239 commands and 110 events. Context types are `normal` and `user`. A cross-origin
  frame has its own target. The objectId format is `{"injectedScriptId":N,"id":M}`. An object the hidden frontend
  holds answered a guessed id, which is why ids must be issued.
- A raw `DOM.getDocument` rebinds the tree, so raw answers it from the frontend's own document.
- Raw results through the relay:

  | Result | App peak growth | Main-actor stall | Outcome |
  |---|---|---|---|
  | 4 MiB of ASCII | +8 MB | 7 ms | kept |
  | 2 MiB of control characters | +27 MB | 15 ms | refused, `too-large` |
  | 8 MiB plus one byte | +16 MB | 7 ms | refused |

  Larger relays were not measured.

### Checks

- Implementer, final round:
  - `make fmt-check`, `make lint`, `make check`
  - `caffeinate -dimsu make test-package`
  - `make update-adapter-digest`, then `make test-webkit-smoke`
  - `make build`, `build-for-testing`
  - `BrowserAppletTests` 3 runs in a row
  All passed. Each confinement gate test failed with its gate removed.
- Coordinator:
  - A full `caffeinate -dimsu make test-package` on M9's first build: exit 0.
  - `make test-app-select` on the five browser and controller UI classes: not run. Twice it failed to start with "Timed out while enabling automation mode", which means the screen was locked or asleep. The final review's full UI run covers it.

### Best guesses for the user's ruling at the end

- Raw does not imply UTERM-019's powers. Cookies, reload, and snapshots are refused, and a gesture needs browser
  input.
- DOM and CSS edits and `Runtime` evaluation count as page state. They need `browser-script` as well as raw. The
  `resolve*` commands are included, conservatively.

### Review findings

- Fixed: page code ran under raw alone, and the review text claimed confinement it did not have.
- Fixed: nested object ids went unchecked.
- Fixed: pane Stop left raw running.
- Fixed: guessed object ids could read or release the frontend's objects.
- Fixed: canvas and layer content were readable.
- Fixed: other-origin frames and style sheets were reachable.
- Fixed: proposal text and the ADR deviation scope.
- ADR check: ADR-07 and ADR-08 now carry an explicit deviation for the raw relay. Raw's bundling of other inspector
  powers is the user's own 2026-11-11 choice ("five permissions plus raw"), and its review text discloses it.

## Final review of the second run

The row review was also the final review and the ADR review. It covered the run's commits from "Run a controller's
scripts without the user's activation" through "Let a controller send raw inspector commands to its own tab".
Another session's commits in the same range were left out. Those cover UTERM-075, UTERM-076, UTERM-024, UTERM-043,
ADR-17, the chrome-name bug, and the flaky-test logs.

### Findings

- Fixed. `evaluate-on-frame` never marked its tab as scripted, so code a debugging controller ran stayed in the page
  after the run. It is now cut at run end, and the review text says so.
- Fixed, confirmed with real WebKit. The hidden inspector's storage isolation stuck to the tab's frontend view. In
  three orders the user's own Web Inspector then ran on in-memory storage, without the user's settings, breakpoints,
  or overrides. The orders were after a watch ended, after it closed, and at handoff. The isolation is now released
  when a session's cleanup ends. A watch started on a tab whose user inspector had been open also failed to connect.
  That is fixed too.
- Fixed. The control command id counter could run into the raw id range. Control ids now cycle inside their own span
  and skip ids still in flight.
- Fixed. The Decision Log now quotes the prior text of every 2026-12-01 amendment. "ADR Deviations" covers every
  event relay: console, network, and raw. The Isolation wording says one consistent thing.
- Fixed. Stale comments and a test that mirrored its own switch.
- Added. A real-app UI test checks that the private capabilities are listed, that a console watch delivers a page
  log, and that a plain `run-script` opens no pop-up. It compiles. It has not run, because the screen was locked.
- Not changed. Real sleeps in a few control and debugger tests have no cheap completion signal to replace them.
- The ADR check named three possible ADR subjects. Per the bar, none is raised as an ADR. They are listed for the
  user:
  - the relay ruling as a standing exception to ADR-07 and ADR-08
  - the hidden frontend as a private-API bridge
  - how ADR-14 P8 applies to bundled powers

### Best guesses added for the user's ruling

- `evaluate-on-frame` needs browser script as well as browser debug, to match raw page code.
- Control ids cycle rather than ending the session, since a refused resume would leave a page paused.
- A hidden frontend is closed at the end of every session, so a restart reloads it. A visible user inspector is
  closed and shown again at handoff, so its window flickers once.

### Checks

- Implementer, final round:
  - `make fmt-check`, `make lint`, `make check`
  - `make update-adapter-digest`, then `make test-webkit-smoke`
  - `make build`
  - `BrowserAppletTests` 3 runs in a row
  All passed. Each new gate test failed with its gate removed.
- Coordinator: a full `caffeinate -dimsu make test-package` after the last change exited 0 in 11 minutes.
- Not run: the full `caffeinate -dimsu make test-app`. It failed to start with "Timed out while enabling automation
  mode", as did every UI run since about 03:52 local. The screen was locked. Run it once by hand before landing.
  - The UI classes most at risk are `BrowserRemoteUITests`, which holds the pause-card tests and the new real-app
    test, and `BrowserUITests`, `BrowserPageUITests`, `ControllerRunUITests`, and `ControllerConsentUITests`.
  - M9 and the final fixes never ran in any UI test.

### Finish

UTERM-020 is `implemented`, and the proposal index says so. Its queue row moved to the end of `history.md`.
`proposals.py check` reports nothing.

