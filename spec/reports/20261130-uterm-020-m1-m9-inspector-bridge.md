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
| UTERM-020 M5 | BLOCKED: waits for the user's decision on unbounded ingress |
| UTERM-020 M6 | BLOCKED: waits for the user's decision on unbounded ingress |
| UTERM-020 M7 | BLOCKED: waits for the user's decision on unbounded ingress |
| UTERM-020 M8 | BLOCKED: waits for the user's decision on unbounded ingress |
| UTERM-020 M9 | BLOCKED: waits for the user's decision on unbounded ingress |

M5 through M9 stay NOT STARTED in the proposal. Per the user's ruling, they wait because neither inspector route
bounds host ingress. Their proposal status changes only when the user decides what to defer or redesign.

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

## For the user

- Pending overrides on two decisions you kept: "Web Inspector on a controller tab" and "Effective target scope". Each
  records what M1 measured, and the wording the run recommends.
- M5 through M9 wait for your decision. Neither inspector route bounds what page data reaches the app process. The
  hidden bridge passes whole protocol results through the app, and its frontend enables its own domains at connect.
  webinspectord refuses third-party debuggers. The proposal's "Fallback order" asks you what to defer or redesign.
- `spec/bugs/20261130-run-script-grants-user-activation.md` needs a design call. Plain `run-script` grants user
  activation, so `run-gesture-script` adds no power over it on this build.
- The full UI suite has not run on this work.
