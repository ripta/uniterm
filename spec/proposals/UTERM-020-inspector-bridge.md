# UTERM-020: Inspector Bridge

**Status:** implemented
**Created:** 2026-11-11
**Updated:** 2026-12-28

## Dependencies

- UTERM-019, for controller tabs' capabilities, page events, permissions, and trusted input
- UTERM-005 M8 and UTERM-004 M6, through UTERM-019

## Impacts

- UTERM-019 — "Capabilities": the set gains private-API capabilities, reported from this proposal's startup probe.
- UTERM-019 — "Page events": the buffer gains console, exception, and network event types.
- UTERM-019 — "Trusted input": script evaluation with a user gesture falls under browser input.

## ADR Deviations

- ADR-08, "The main thread never waits on work whose duration uniterm does not bound", for a profile's relay. The host
  never waits on a profile with the main thread, since the call and its chunks are asynchronous. WebKit carries the whole
  `ScriptProfiler.trackingComplete` message through the app before the frontend can read its length, and no protocol
  option limits its depth or its samples. uniterm bounds only the profile's duration, at 5 seconds, and what it keeps and
  forwards, at 8 MiB. The relay's own cost is not bounded. Measured worst case on a debug build, with a page that
  recurses 8,000 deep: a 1.5 second profile put a message of 39,034,108 characters through the app, the app's main
  actor stalled for 67 ms, and nothing was delivered for a 5 second profile in 23 seconds. The user's ruling of
  2026-11-30 accepts WebKit's relay as unbounded ingress, and this entry applies it to the profiler.
- ADR-07, "a design that lets one part's failure end the app states why isolation is not possible there, and what bounds
  the exposure", for the same relay. The relay runs in the app's own process, as the public script API's does, and the
  frontend cannot read it before it arrives. The exposure is the app's memory while the message crosses. The measured
  worst case is 130 MB of peak footprint for a 1.5 second profile of the recursive page. What bounds it is the
  controller's own grant of `browser-debug`, whose review names profiles, the 5 second duration, and the refusal of
  a message past 32 Mi characters after it arrives. Nothing bounds the message before it arrives. The "Native
  private-call failures" exception is unchanged and does not cover this.
- ADR-08 and ADR-07, for the relay of a raw `send-raw` result. WebKit carries the whole reply of an admitted raw command
  through the app before the frontend can read its length, and the table bounds no reply's size before it is sent.
  uniterm bounds only what it keeps and forwards: a result past 8 MiB, or past 32 Mi characters, is refused with its
  size, and the rest is held in the frontend and pulled in 16 KiB chunks. The host never waits on a reply with the main
  thread, since the call and its chunks are asynchronous. The exposure is the app's memory while the message crosses.
  Measured on a debug build in the smoke driver: a result of 4 MiB of ASCII gave +8 MB of peak footprint and a 7 ms
  stall of the main actor, 2 MiB of control characters (which escape to 12 MiB) gave +27 MB and a 15 ms stall, and a
  result of 8 MiB + 1 gave +16 MB and was refused. A second run gave +8 MB and a 6 ms stall, and +28 MB and a 15 ms
  stall, for the first two. Larger relays were not measured, so their cost has no ceiling here.
  What bounds the exposure is the controller's own grant of `browser-inspector-raw`, whose review names what raw
  reads, and `browser-script` for page code, together with the refusal of the commands that have no bound. The user's
  ruling of 2026-11-30 accepts WebKit's relay as unbounded ingress, and this entry applies it to raw. The "Native
  private-call failures" exception is unchanged and does not cover this.
- ADR-08 and ADR-07, for the relay of every event. WebKit carries each event of a domain the frontend enabled through
  the app before the frontend can read its size. That covers console messages and exceptions, network events with their
  headers, and raw events. The host never waits on an event with the main thread, since each arrives as a script message.
  The user's ruling of 2026-11-30 accepts WebKit's relay as unbounded ingress, and this entry applies it to events.
  uniterm bounds what the frontend forwards and what the app keeps, and not the relay. The frontend gives each lane a
  rate limit and a queue that drops its oldest event. Console allows a burst of 256 and 200 a second, with a queue of
  64 events or 64 KiB. Network allows 512 and 400 a second, with 128 events or 128 KiB, and parses a message up to 4 MiB.
  Raw allows 128 and 64 a second, with 64 events or 128 KiB. A forwarded message is at most 16 KiB, and an envelope is
  at most 64 KiB. A console report past 16 KiB arrives with no text. The app keeps 256 typed events for each tab and 512
  KiB for each run. The raw ring keeps 1,024 events or 1 MiB for each tab, at most 16 KiB each, and 8 MiB for each run.
  Measured: a flood of 5,000 logs left the typed lane its 334 or 335 events and counted 4,804 on the raw lane as `rate`. No
  measurement covers the relay of one very large event, such as a console message with a string of many megabytes, so
  its cost has no ceiling here. What bounds the exposure is the controller's own grant of `browser-console`,
  `browser-network-read`, or `browser-inspector-raw`, whose review texts name these events. The "Native private-call
  failures" exception is unchanged and does not cover this.

## Summary

Controller scripts get console output, network traffic with bodies, request interception, emulation, and debugging in
their own browser tabs. These reach past public WebKit API. uniterm gets them by driving a hidden Web Inspector
frontend, and by calling a few private WebKit methods directly. A compatibility layer fails closed: a missing method
turns a capability off, and recoverable runtime failures reach the script as errors. Fixed native private calls retain
the explicitly bounded app-crash exposure under "Native private-call failures", approved at the review gate.

## Motivation

UTERM-019 covers what public WebKit API allows. The findings note, `spec/reports/20261111-wkwebview-automation-vs-cdp.md`,
lists what it cannot reach: every request and response with bodies, interception and mocking, throttling, console
output from workers, the debugger and profilers, CSS matched rules, and timezone emulation. Those are the parts of the
Chrome DevTools Protocol that make a browser debuggable from a script.

WebKit's own Web Inspector already speaks a protocol with all of them. `-[WKWebView _inspector]` returns a
`_WKInspector`, and its `inspectorWebView` returns the inspector frontend, a WKWebView owned by uniterm's process. A
bridge script in that frontend could send protocol commands and receive events. The note's probe found these names on
macOS 26.6.2. Nobody has tried the bridge yet.

uniterm will not ship on the App Store, so private API is acceptable on that ground.

## Design Decisions (Settled)

### Scope

Decision: every command acts only on a tab the controller opened, as UTERM-019 "Scope of every command" defines it. A
tab a page opens from a controller tab belongs to no controller.

### What scripts see

Decision: typed commands for each area, plus raw protocol passthrough behind its own permission.

- Console, network observation, network control, emulation, and debugging each get typed commands with schemas.
  uniterm's command names stay fixed when WebKit's protocol changes underneath them.
- A raw command sends one inspector protocol message to a controller tab and returns the reply. Its approval review says
  it reads the tab's DOM, styles, and the main origin's storage and events, that running page code or editing the page
  needs browser script as well, and what page code can do. Unknown effect scopes are refused under "Effective target
  scope". Amended 2026-11-11 and 2026-12-01; see Decision Log.
- Raw replies are page-controlled data, validated for size and shape like any other reply.

Rationale: typed commands keep the permission split meaningful and hide WebKit's churn. The raw command reaches what
nobody has curated yet, such as most debugger detail, for a controller the user trusts that far.

### Permissions

Decision: five new typed permissions plus one for raw, each separate, per ADR-14. Amended 2026-11-30 and 2026-12-01;
see Decision Log.

- Browser console covers console messages and exceptions, including workers whose exclusive scope is established
  under "Effective target scope". Amended 2026-11-11; see Decision Log.
- Browser network read covers observing requests and responses, and reading bodies.
- Browser network control covers interception, mocking, cache control, and throttling where the WebKit protocol has
  `Network.setEmulatedConditions`.
- Browser debug covers the debugger, profiles, and CSS matched rules. Evaluation in a paused frame runs page code, so
  it needs browser script as well. A heap snapshot is refused as unsupported.
- Browser emulation covers timezone and device-scale overrides.
- Browser inspector raw covers admitted raw protocol reads and events under "Effective target scope". A raw command
  that runs page code or changes the page needs browser script as well. Its review states what raw reads, what page
  code can do, and that raw never pauses, intercepts, sets breakpoints, or captures. Amended 2026-12-01; see Decision
  Log.
- Script evaluation with a user gesture falls under UTERM-019's browser input. It grants the same real user activation
  that synthesized input does.
- An approval stored before these permissions existed covers none of them.

Rationale: ADR-14 grants a permission only for an explicit scope, so each power is its own permission. Bodies can hold
credentials, so reading them is its own grant.
Interception can change what the user's signed-in session sends, so it is separate from reading.

### Fallback order

Decision: if a route fails, the next one is tried in this order.

1. The hidden inspector frontend bridge.
2. Safari's remote-inspector protocol to `webinspectord`. It likely requires an Apple-only entitlement.
3. Only the private methods uniterm calls directly, per "Direct private methods". Console, network bodies,
   interception, throttling, and debugging are deferred.
4. A local proxy that terminates TLS with a uniterm CA the user trusts. This is a last resort and needs its own
   decision before anyone builds it.

If both transport proofs fail, direct methods remain eligible under their own gates. M5 through M9 stay NOT STARTED
until the user decides what to defer or redesign. Milestones never take a `deferred` status. That later decision uses
the following revisit hook; this review does not drop or defer any milestone. Amended 2026-11-11; see Decision Log.

Both transport proofs failed bounded ingress on 2026-11-30. M5 through M9 build on the hidden bridge. WebKit's relay
through the app process counts as unbounded ingress, as the public script API's already does. uniterm bounds what it
keeps and forwards: its rings, its body budgets, and its chunked results. Bulk calls, such as large bodies, heap
snapshots, and profiles, get explicit size limits. Amended 2026-11-30; see Decision Log.

**Revisit:** when a macOS release changes `_WKInspector` or the inspector frontend; on or after 2027-06-15 (the
expected first beta of the next macOS release)

Rationale: the bridge is in-process and needs no entitlement. `webinspectord` is the route Safari itself uses. A
trusted CA could vouch for any site on the Mac if its key leaked, so it comes last.

### Direct private methods

Decision: the direct route does not depend on a successful inspector transport. Each method remains conditional on
tested compatibility and demonstrated tab scope; timezone follows "Timezone scope". Amended 2026-11-11; see Decision Log.

- `_setResourceLoadDelegate:` observes every resource load, without bodies and without modifying anything.
- `_evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:completionHandler:` runs script with user
  activation when the gesture flag is true, and with none when it is false. A controller's run-script uses the false
  form where the record covers the running build. Amended 2026-11-30; see Decision Log.
- `_WKProcessPoolConfiguration.timeZoneOverride` is a candidate for timezone, only under "Timezone scope".
  Amended 2026-11-11; see Decision Log.
- `_setOverrideDeviceScaleFactor:` sets the device scale.

### The private API boundary

Decision: one module owns every private WebKit call, and a make check fails the build when another module reaches
private WebKit API.

- The module holds the startup probe, every guarded call, and the bridge script.
- It exposes uniterm's own interface to the browser applet. The applet never names a private selector.
- The check follows the pattern of `check-ghosttykit-imports`.

Rationale: ADR-01 wraps libghostty, an unstable dependency, behind uniterm's own protocol in one module. Private WebKit
API is less stable than libghostty, and uniterm cannot pin it, since WebKit ships with macOS.

### Compatibility

Decision: private API fails closed.

- Every private call checks `respondsToSelector:`, or the class or symbol lookup, before calling. Nothing links against
  a private symbol, so a removed one cannot stop the app from launching.
- Startup checks local classes, selector type encodings, and the tested adapter record. It reports build support into
  UTERM-019's capabilities set. Live protocol readiness follows "Protocol drift". Amended 2026-11-11; see Decision Log.
- An unavailable capability or recoverable private failure returns a structured error naming the capability. Native
  traps remain the bounded exception under "Native private-call failures". Amended 2026-11-11; see Decision Log.
- The local name, ABI, and manifest checks take milliseconds and run with the unit tests. Live protocol validation
  is asynchronous and belongs to connection readiness, not the startup probe.
- Behavioral smoke tests drive real web views in their own make target, not on every test run. They are meant for each
  new macOS beta and point release, since a probe cannot catch a method whose signature or meaning changed.

### Isolation

Decision: the bridge adds no helper process. What it asks WebKit for, keeps, and forwards stays inside explicit size
limits. Amended 2026-11-30 and 2026-12-01; see Decision Log.

- The frontend's JavaScript runs in a WebKit content process, as the browser's own pages do. M1 proves this before
  anything builds on it. If it is false, ADR-07 needs an exception stated with its bound, and the work stops for a
  decision.
- No bridge call blocks the main thread, per ADR-08. A body past its limit is refused before it is fetched. WebKit
  relays every inspector message through the app before the frontend can read its size. That covers each event, each
  body within the limit, and each result. The user's ruling of 2026-11-30 accepts that relay as unbounded ingress, and
  "ADR Deviations" records it for each kind of relay. uniterm bounds what it asks for, keeps, and forwards, and nothing
  of its bounds the relay itself. A body of 8 MiB measured a main-thread stall of up to 74 ms, which is WebKit's own
  relay work.
- Janet stays in the existing helper, per ADR-10.

### What is never restored

Decision: interception rules, throttling, overrides, breakpoints, and raw subscriptions are never saved in the layout,
per ADR-03. They end with the run or the tab.

### Untested macOS builds

Whether private capabilities turn off on a macOS build that the smoke tests have not passed on. Candidates: off until
the smoke tests record a pass for that build, or on with a warning.

Decision: private capabilities are off unless the app bundles a successful smoke-test record for the exact macOS
build, WebKit version, CPU architecture, and adapter revision. Results are per capability and include all prerequisites.
The record identifies the adapter code actually shipped. Startup still checks local names and Objective-C method type
encodings before allowing a private call. A missing record or check reports the capability unavailable with its reason.
There is no warning-only override. Public capabilities are unaffected.

The smoke-test target records synthetic fixtures and results for release maintainers. It is run in a disposable test
app, never automatically inside the user's running app on an unknown build. Passing records ship with an app update.
This adds compatibility records and a release-maintenance obligation to the existing smoke tests.

Rationale: a selector can keep its name while its signature or behavior changes. Enabling first and warning cannot
protect a running terminal session from that failure. Converged in one critic pass.

Changed by the user on 2026-12-23; see Decision Log.

### Raw events

Whether events from raw subscriptions land in UTERM-019's per-tab buffer, or in a buffer of their own.

Decision: raw subscriptions use a separate ring for each run, tab, and bridge session. Its read command requires
browser inspector raw at admission and completion. It has its own cursor and dropped count, which is cumulative for the
session, and its reply carries the ring's generation. Amended 2026-12-01; see Decision Log. Typed inspector events
enter the typed buffer only under their typed permission. Raw authority can read the raw representation instead.

The raw ring retains at most 1,024 events or 1 MiB of serialized event data, whichever comes first. One raw event is at
most 16 KiB. Aggregate raw retention is at most 8 MiB per run. Oversized and evicted events increment visible dropped
counts with reasons. Reads fit the serialized byte limit of the whole wire reply and leave unread events behind the
cursor. There are at most 32 subscriptions and one pending raw read per tab. Teardown discards the ring.

The bridge bounds admission before host decoding. Raw traffic cannot consume admission reserved for typed events and
host cleanup. This does not promise priority between different typed event kinds. Oversized raw replies use the bounded
result path under "Response bodies"; raw events are dropped with accounting rather than stored as unbounded payloads.

Rationale: sharing the ring lets raw traffic evict navigation history. Per-subscription rings duplicate retention with
no current need. Converged in two critic passes.

### Web Inspector on a controller tab

What happens when the user opens Web Inspector on a controller tab while the hidden frontend is connected. Candidates:
refuse the user's inspector while a controller holds the tab, end the controller's bridge and tell it, or show the
user's inspector and keep both if WebKit allows it.

Decision: the user's inspector takes precedence. Opening it stops command admission to the hidden bridge, cleans up
its debugger and network state, and invalidates its requests, result references, and subscriptions. Pending calls get
a bridge-ended error. WebKit shows the user's window as the open happens, so the adapter cannot hold it. Admission
stops when the window appears, and bounded cleanup follows. Amended 2026-11-30; see Decision Log.

A failed cleanup shows a stopped/recovery state instead of claiming a safe handoff. It never automatically reloads or
replays a form. The controller can reconnect only by an explicit command after the user's inspector closes. The host
rejects late messages from the old bridge generation. Direct capabilities do not reacquire the inspector implicitly.

Rationale: refusing the inspector leaves the user waiting on the controller. Sharing one frontend gives both parties
control of the same debugger and domains. Converged in one critic pass; handoff races become M1 and M9 checks.

### The hidden frontend's storage

Decision: the hidden inspector frontend runs on storage of its own, in memory. The user's Web Inspector state never
reaches a controller tab, and a controller never touches the user's state. That state covers `localStorage`, which
holds Disable Caches and every other setting, and IndexedDB, which holds Local Overrides and stored breakpoints,
including the special and exception breakpoints. A frontend that cannot be given its own storage does not connect. No
route may fall back to the shared store.

Rationale: WebKit builds every inspector frontend on the default persistent data store, and `_WKInspector` offers no
other. A hidden frontend on that store applied the user's Disable Caches choice to a controller's tab, and anything it
saved reached the user's inspector. The user ruled on 2026-11-30 for separate storage.

**Decided by:** user, 2026-11-30

### Throttling

Decision: throttling is offered only on a WebKit whose inspector protocol has `Network.setEmulatedConditions`. It is
unavailable on this build, whose protocol has no such command. The capability `browser/network-throttle` stays in the
set of names and always reports unavailable here, and its command refuses as unsupported, naming the capability. It is
not built on another route.

**Revisit:** when a macOS release adds `Network.setEmulatedConditions` to WebKit's inspector protocol; on or after
2027-06-15 (the expected first beta of the next macOS release)

**Decided by:** user, 2026-11-30

### Response bodies

How large a body may be, and how it reaches the script. Candidates: inline in the event up to a limit, or fetched on
request by a request ID while WebKit still holds it.

Decision: events contain metadata and opaque request references, never inline response bodies. Fetching a body
requires network read. A reference binds the run, tab, bridge session, navigation generation, and protocol target.
A missing or evicted WebKit body returns an expired-result error. Fetch never repeats the network request.

A fetched body is at most 8 MiB decoded, and a text body at most 2 MiB. Retained text, binary, and base64
representations count toward a 32 MiB per-run budget, including in-flight chunks and temporary copies owned by the
adapter. One transfer is active per tab. The frontend retains it for at most 30 seconds from creation, or until
explicit release. Closing, revoking, replacing the view, or ending the session invalidates it immediately. Amended
2026-11-30; see Decision Log.

Chunks carry at most 16 KiB of decoded data. JSON and base64 overhead count toward the existing 32 KiB argument and
64 KiB control-message limits. The full reply fits ScriptWire's reply payload limit. Only bounded chunks cross from the
frontend into the app's own code. Bulk decoding and slicing happen in the frontend's content process. The host
independently validates each chunk's size, shape, reference, offset, and remaining quota before forwarding it.

Profiles and oversized raw command results use the same bounded result path and per-run budget. Their retained
representation is capped at 8 MiB per result. A profile also ends at 5 seconds. A heap snapshot is never asked for,
since it has no size bound before WebKit sends it. No sensitive temporary files or filesystem grants are
introduced. Integration reuses UTERM-019's eventual large-result mechanism if it satisfies these bounds. This proposal
does not decide how UTERM-054's host capture makes snapshots, or how UTERM-019's PDFs or JavaScript values work.
Amended 2026-11-28 and 2026-11-30; see Decision Log.

WebKit materializes the whole protocol result internally before the frontend can reject it. M1 measured that WebKit
routes that data through uniterm's process. The user ruled on 2026-11-30 that this relay counts as unbounded ingress,
as the public script API's already does. A body therefore crosses WebKit's relay whole. uniterm refuses before it
fetches anything past the limit, when the size is unknown, or when the load is unfinished, and it bounds what it keeps
and forwards. Each bulk call gets explicit size limits, decided in the milestone that builds it. Amended 2026-11-30; see
Decision Log.

Rationale: lazy fetch preserves the event budget and fits the existing wire without discarding useful bounded bodies.
The fixed limits are explicit product bounds. The 2 MiB text limit is measured, from the relay cost of control-character
text. The others are policy values, not WebKit thresholds. Converged in one critic pass; ingress and aggregate-accounting
caveats become M1/M6 checks. Amended 2026-11-30; see Decision Log.

### A paused page

What happens when the debugger pauses a page and the script stops responding. Candidates: resume at run end only, resume
after a timeout, or let the user resume from the pane.

Decision: every debugger pause has a fixed 30-second deadline measured by a host timer independent of the script.
The pane immediately offers Resume and Stop. A heartbeat or another controller call cannot extend the deadline.

Deadline, user Resume/Stop, run end, revocation, or bridge loss resumes the page and removes the bridge's breakpoints
and pause-on-start state. Deadline or user recovery disables controller debugging for that session so a recurring
breakpoint cannot pause it again. Reconnection requires an explicit command. Raw debugger calls follow the same rule.
Pending command replies never block the host timer or recovery controls.

If cleanup cannot confirm a resume, the bridge ends and the pane shows the stopped state with explicit tab recovery.
It never reloads or replays a form automatically. Recovery and resume act on the old session only; they cannot affect
a replacement web view or the user's inspector.

Rationale: run-end cleanup leaves a live but unresponsive controller's page paused. User recovery alone requires
attention. The deadline supplies unattended recovery without taking that control away. Converged in one critic pass;
recurring breakpoints become an M8 check.

### Timezone scope

`timeZoneOverride` sits on the process pool configuration, so it may apply to every page, not one tab. Candidates:
offer it only when no user tab would be affected, give controller tabs their own configuration if WebKit allows it, or
use the inspector protocol's override instead if it is per page.

Decision: timezone is available only through a route proven to affect the addressed controller tab alone. Prefer a
per-target protocol override when the shipped schema and behavioral tests establish it. A process-configuration route
is allowed only when tests prove isolation despite WebKit's process sharing and reuse. A fresh process-pool object is
not proof. The browser keeps its existing shared website data store and logins.

The tests cover two controller tabs with different zones, existing and later user tabs, navigation, process reuse,
view replacement, and teardown. No user tab or other controller changes zone. If neither route passes, timezone reports
unavailable and returns a structured error. Existing tabs are not silently recreated to apply it. This qualifies
"Direct private methods": timezone is a candidate there, not a promise that process-pool configuration is tab-local.

Rationale: having no user tab now does not protect a later one. A new profile changes the settled storage behavior.
The safe result can be unavailability when the platform cannot honor tab scope. Converged in one critic pass.

### Effective target scope

How raw commands and worker observation/control preserve the tab-only boundary when WebKit exposes shared targets or
state. Candidates: validate routing identifiers only; admit commands only with an established effect scope and teardown
contract; or put controller tabs in new isolated profiles.

Decision: a routing ID alone is insufficient. Typed and raw methods are admitted only when the tested adapter has an
established effect-scope and teardown contract for them. Unknown or unconfineable methods return an error before
effects. Raw parameters stay protocol-shaped; the adapter need not provide typed wrappers for every accepted method.

The router owns protocol request IDs and subscriptions. Nested Target and Worker messages are unwrapped and checked.
Every referenced target must remain a live, owned descendant of the addressed tab. No page-created popup, other tab,
global store administration, or unknown target is reachable. Enabling instrumentation or pausing on attachment also
requires this check, for every command the adapter sends. The shipped frontend enables its own domains when it
connects, before any adapter command. Those attach to the one page target the inspector was built for. Navigation,
scheme, and native-handoff safeguards still apply through raw commands, as the rules every tab follows. Amended
2026-11-21 and 2026-11-30; see Decision Log.

Shared storage effects of ordinary page operations retain the browser's existing semantics. Tab ownership is not
storage isolation. Raw permission cannot expand origin/storage authority beyond operations attributable to the tab.
Worker events and debugging require provable attribution and exclusive effect scope. A shared/service worker with
other clients or unknown ownership is unavailable. Ownership is checked again as clients and targets change.

Every admitted stateful method has a verified reset on session end. Calls that can install untracked persistent
inspector state are refused. Session teardown ends admission first, cancels pending work, resets debugger/network/
emulation state, and invalidates references before the user's inspector or a new session can take ownership.

Rationale: unrestricted forwarding cannot establish tab-only effects in shared storage or worker contexts. New profiles
would change shared logins without solving target association. Converged in one critic pass. This narrows the blanket
raw and worker promises and was approved at the final review gate.

### Native private-call failures

Whether "never crashes the app" can cover an ABI-compatible private method that traps or corrupts native state.
Candidates: retain the unconditional guarantee; state an ADR-07 exception for the unavoidable in-process WebKit calls,
with tested-build admission and explicit residual risk; or redesign browser hosting in another process.

Decision: recoverable private failures return structured errors. An ABI-compatible native trap or memory corruption
cannot be safely converted to one. The fixed native call sites that address the app-owned WKWebView are a stated
ADR-07 exception, approved at the final review gate. A helper cannot call methods on that view across a process boundary.
Moving the view would require a separate browser-rendering and input-hosting design.

The exception covers only the native compatibility adapter. It accepts no caller-named selector, symbol, pointer, or
FFI operation. Tested-build admission and ABI/name checks guard each fixed call site. Arguments and messages are
bounded. Missing names and incompatible signatures are refused without calling the method. Recoverable protocol,
WebKit completion, validation, and timeout failures become errors. A residual native defect can still end the app.

Frontend JavaScript remains outside the app. This exception does not widen what traverses the app. WebKit's own relay of
a protocol result through the app is accepted as unbounded ingress under the user's ruling of 2026-11-30, and uniterm
bounds what it asks for, keeps, and forwards. The exception's scope is unchanged. Uniterm does not run unknown-build
behavioral probes inside the user's app. Amended 2026-11-30; see Decision Log.

Rationale: keeping the unconditional no-crash promise is false for native traps. Remoting browser hosting adds an
unproven architecture outside this review's scope. Converged in one critic pass. The residual risk is recorded as
medium likelihood and high impact; the user approved replacing the earlier guarantee at the review gate.

### Versioned contracts

Decision: the new commands, event kinds, result references, and six permission meanings use UTERM-019's browser schema,
descriptor, and API contracts, which stay at version 0. Unknown permissions never inherit an older approval. Stored
policies cannot authorize a meaning they did not approve. Result references are opaque, ephemeral, and valid only in
their own run and session; they are not persisted data formats.

The app and its command/helper can skew during an in-place bundle update. An old helper against a new app, or a new
helper against an old app, is refused by name before effects, since a wire, API, or schema this build does not know is
an unknown name. The wire, the API, and the schemas are at version 0 under UTERM-063, so nothing bumps. No new frame
kind or larger frame is introduced here. A wire change found necessary during integration lands in place, takes a new
name for a changed meaning, and is refused by name in both directions. It cannot silently reinterpret a message.
Amended 2026-11-27; see Decision Log.

WebKit and the app also update independently. Old adapter/new WebKit and new adapter/old WebKit are both eligible only
for a passing exact tuple and successful connection validation. Otherwise private support is unavailable. Public
operations keep their own support rules. No deployment order or production deployment gate is required.

Rationale: platform version checks do not substitute for caller compatibility or permission semantics. This makes
explicit the existing rejection rules across the units this proposal joins.

### Protocol drift

How the startup probe detects inspector protocol changes. Candidates: read the protocol definitions the frontend loads
and check each command uniterm uses, or send a harmless command per domain at first use.

Decision: startup reports build support from the tested adapter record and local name and ABI checks. It never starts
an inspector or waits for WebKit. Session readiness is separate from that immutable support set.

On connection, the adapter asynchronously compares available frontend registration metadata against its expected used
methods, request parameter categories and optionality, reply/event field names, and target applicability. Missing or
incompatible metadata fails readiness. M1 establishes what the shipped frontend actually exposes. The adapter does
not assume it exposes recursively typed reply/event definitions: upstream InspectorBackend.js does not.

The adapter owns complete recursive schemas for curated command arguments, actual replies, and event values. Every
actual message is validated against those schemas at the boundary. Invalid data fails and invalidates the affected
session. A bounded non-mutating handshake checks the live route. Behavioral smoke tests cover semantics the metadata
cannot prove. Raw envelopes and target wrappers still receive shape, size, and effect-scope validation.

No inspector-backed command executes before readiness succeeds. Each new inspector session or replacement target
validates again. A late completion cannot ready its replacement. Direct native commands use local compatibility and
scope checks without opening an inspector. Errors name the affected capability without changing the startup support set.

Rationale: requiring full live type definitions would unnecessarily disable frontends exposing only shallow
registrations. A harmless command alone misses drift elsewhere. Registration checks plus actual-value validation are
attainable and complementary. Reopened once and converged in one critic pass on new source evidence; the original
question converged in two passes. Amended 2026-11-11; see Decision Log.

## Design Decisions (Open)

None.

## Risks

- **Raw or worker effects escape the controller tab** — likelihood: medium, impact: high. A routed command can touch
  shared browser storage or a worker used by another tab. Mitigation: "Effective target scope" must establish effect
  confinement before admission; routing IDs alone do not prove it.
- **A tested native private call still traps in the app** — likelihood: medium, impact: high. Names and ABI checks
  cannot catch every semantic change or native defect. The higher likelihood is used because no runtime safety proof
  exists. Mitigation: tested-build admission, restricted fixed call sites, and bounded inputs reduce exposure. The
  residual in-process exposure was explicitly accepted at the review gate under "Native private-call failures".
- **A macOS update removes private capability availability** — likelihood: high, impact: medium. An untested tuple is
  intentionally disabled until an app update supplies passing records. Mitigation: release smoke tests cover each
  supported build; errors name the unsupported tuple and preserve public automation.
- **Unbounded protocol materialization crosses the host** — likelihood: medium, impact: high. Frontend slicing alone
  cannot bound WebKit's internal routing. Mitigation: M1 measured oversized messages, and the user's ruling of
  2026-11-30 accepts the relay as unbounded ingress. Each bulk capability bounds what it asks for, keeps, and forwards,
  and refuses a result past its limit before it is fetched. Amended 2026-11-30; see Decision Log.
- **The automation foundation changes during implementation** — likelihood: high, impact: medium. UTERM-019's
  permission descriptor, asynchronous commands, and large-result contract are still in design. Mitigation: integrate
  against its settled contract, reuse compatible result transfer, and recheck admission and wire limits in M3.

- **A macOS update breaks a private path in a way the probe cannot see** — likelihood: high, impact: medium. A method
  keeps its name and changes its meaning. Mitigation: smoke tests run on each beta and point release. Recoverable
  failures return errors. The native-trap residual is listed separately.
- **The bridge depends on the inspector frontend's internal JavaScript** — likelihood: high, impact: medium. That code
  has no contract at all. Mitigation: the bridge lives in the one private module, and the probe checks for the objects
  it uses.
- **Network read hands a controller the user's credentials** — likelihood: medium, impact: high. Bodies and headers can
  hold tokens. Mitigation: network read is its own permission, its review says so, and it covers only controller tabs.
- **Interception can change what a signed-in session sends** — likelihood: medium, impact: high. Mitigation: network
  control is its own permission, limited to controller tabs.
- **Raw passthrough grants all admitted inspector powers** — likelihood: medium, impact: high. Accepted: its review
  says so, and "Effective target scope" refuses methods whose effects or teardown are not established.
- **Both connection proofs fail** — likelihood: medium, impact: high. Most of this proposal would then be undone.
  Mitigation: connection proofs come first, and "Fallback order" preserves a user decision before any deferral.
- **The capability names become a published contract** — likelihood: high, impact: medium. Mitigation: names are
  append-only and never change meaning, as UTERM-019 "Capability names and the unavailable error" settles. Amended
  2026-11-11; see Decision Log.

## Milestones

### M1: Hidden inspector connection adapter

**Status:** DONE

Starts after UTERM-019 M1. Implements the first private-module connection slice and proves the route before dependent
features. A failed proof records the error and keeps its capability unavailable; it does not ship an unverified path.

- A hidden inspector frontend connects to a controller tab without showing a window, or the result is recorded
- A bridge script in the frontend sends one protocol command and receives its reply and one event, or the result is
  recorded
- Whether the frontend's JavaScript runs outside uniterm's process is recorded, with how it was measured
- Whether the user can still open Web Inspector on that tab is recorded
- The result and the macOS build are recorded in the As built block, and the user rules on the next step
- A user opening Web Inspector stops hidden-session admission before cleanup; late replies cannot revive it
- Oversized protocol bodies are measured at the host boundary; full results never enter host callbacks before slicing.
  The user's ruling of 2026-11-30 counts WebKit's relay as unbounded ingress, so this holds for what the adapter
  forwards and not for what WebKit relays. Amended 2026-11-30; see Decision Log.
- The frontend cannot receive a controller message from the inspected page, another view, or an old session
- Targets are owned before instrumentation is enabled; replacement targets require fresh validation
- The shipped frontend exposes the registration metadata the adapter needs, or connection reports unavailable

**As built:**

Result: the hidden bridge works, and the user's ruling stops at the ingress check. WebKit routes a whole protocol
result through uniterm's own process before the frontend can slice it. Bulk results stay off, and M6 and M8 wait for a
design decision. The ruling does not drop M2. The Decision Log entry of 2026-11-30 records the measurements.

- The platform was macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3, arm64.
- Every measurement used a standalone `WKWebView` with a non-persistent store, not a `BrowserTab`. The adapter takes
  any web view. Wiring a tab belongs to the private API module milestone.
- A hidden frontend connects with no window. `_WKInspector connect` creates the frontend view, and no window exists
  until something shows it. The inspected page needs the private developer-extras preference. It does not need
  `isInspectable`, so Safari's Develop menu still does not list controller tabs. The adapter restores the preference
  when the connection closes. While it is on, the page's context menu offers Inspect Element, which is the user's own
  route to the handoff.
- The bridge sent a protocol command and read its reply. It read `Console.messageAdded` for a page `console.log`.
- The frontend runs in its own WebContent process. The check reads `_webProcessIdentifier` of the frontend view, of
  the inspected view, and the app's own process id. The three differ, and the connection fails when the frontend's
  equals the app's.
- The user can still open Web Inspector on the tab. Showing the tab's `_WKInspector` makes the same frontend visible.
  The adapter sees the window appear and stops admission first. WebKit does not let it hold the open, so cleanup runs
  after the window is up. Safari's Develop menu is a separate route that needs `isInspectable` and was not tried.
- The frontend registers 238 commands and 110 events. A command carries its parameter names, types, optionality, reply
  field names, and target types. An event carries its parameter names. Nothing is recursive. The adapter checks what
  it uses and reports unavailable on a mismatch.
- The frontend enables its own domains when it connects, Console, Debugger, and Heap among them. Page data from those
  domains reaches the app process from the moment of connection, whatever the adapter admits. The bridge forwards only
  the validated page target's events. A test shows `Debugger.scriptParsed` arriving with no adapter command, so the
  frontend's instrumentation sits on that target. Every adapter command waits for the target to be validated, and a
  replacement target must be validated again.
- Because the frontend owns those domains, the handoff does not switch any of them off. Switching Console off left the
  user's inspector blind to page warnings, and showing the frontend did not switch it back on. The adapter admits no
  method that enables or disables a domain.
- The adapter admits only methods whose result is bounded by what the method is. M1 admits
  `Console.getLoggingChannels`. No flag bounds a `Runtime.evaluate` result, since a string result comes back whole
  with or without `returnByValue`. `Runtime.evaluate`, `Network.getResponseBody`, and `Page.getResourceContent` are
  refused before anything is sent. Tests widen the admission to measure.
- The frontend's forward limit counts UTF-8 bytes. An earlier count of UTF-16 units let 30,000 bytes of CJK text
  through as a 10,000-unit message.
- A command that times out or is cancelled is released in the frontend. Without that, a page that never replies could
  fill the frontend's 256 pending slots.
- A closed frontend's view comes back from WebKit on the next connect, still showing the old document, and then
  reloads. `end` leaves the hidden frontend connected so a reconnect reuses a settled page, and `close` closes it.
  A failed connect closes it too and ends with the failure's own reason.
- A frontend reload ends the session as `frontendGone`. The bridge died with its document, so there is nothing to
  clean up.
- No capability, permission, or script command is exposed. `BrowserApplet` depends on the new module and calls
  nothing in it yet. Its existing private process-id read still names its own selector, which the module boundary
  check will move.

### M2: Remote-inspector transport fallback

**Status:** DONE

Records whether uniterm can use the remote-inspector route. M2 adds module code only if the route connects.
Amended 2026-11-30; see Decision Log.

- Whether uniterm can connect to `webinspectord` and reach its own web views is recorded, with the error if it cannot
- Whether that route's protocol traffic would cross uniterm's process is recorded, and whether it was measured
- The next step follows the user's ruling of 2026-11-30, and the Decision Log records which branch applied

**As built:**

Result: the route does not connect. The daemon refuses the debugger connection for want of an Apple-only
entitlement. An ad-hoc signed probe that claims the entitlement is killed at launch. No module code was added. The
route's traffic was read from the API shape and not measured. Both transport routes fail by the ruling's terms, so M3
and M4 run and M5 through M9 wait for the user.

- The platform was macOS 26.7.3 (25G342). `com.apple.webinspectord` vends `com.apple.webinspector` for apps that
  register and `com.apple.webinspector.debugger` for debuggers. The daemon is
  `/System/Cryptexes/App/usr/libexec/webinspectord`. It carries `com.apple.private.webinspector.webinspectord`.
- Safari holds `com.apple.private.webinspector.remote-inspection-debugger`. Safari's own signature lists it among
  its entitlements, next to the two service names.
- An unentitled probe connected to both services and sent one message each. Each call returned "Connection
  interrupted" as its reply, and neither returned a reply object. The debugger service also raised "Connection
  invalid" and "Connection interrupted" events. The daemon's log for the probe's pid reads "Debugger Connection from
  PID (20839) did not have entitlement". The probe's debugger connection then reported "Re-initialization
  successful" with the interrupted error. Registering as an app is not the debugger route. It gives no view of
  another process's web views.
- A probe ad-hoc signed with the entitlement was killed at launch by SIGKILL, with exit status 137 and no output.
  The kernel log for that pid reads "load code signature error 4 for file" the probe, then "AMFI: hook..execve()
  killing bash: Attempt to execute completely unsigned code (must be at least ad-hoc signed)". The log names AMFI as
  the killer. It does not name the entitlement as the reason, and its wording about unsigned code does not match
  a binary that `codesign` reported as signed. The cause stays unconfirmed.
- The closure rests on that one ad-hoc-signed probe. A Developer ID signature, a provisioning profile, and the SIP
  and AMFI settings were not tried. The route is closed for an ordinary ad-hoc build. Whether any signature could
  hold the entitlement is untested.
- The remote frontend is present at runtime. `_WKRemoteWebInspectorViewController` takes
  `loadForDebuggable:backendCommandsURL:`. Its `sendMessageToBackend:` and `sendMessageToFrontend:` each take one
  `NSString`. `_WKInspectorDebuggableInfo` is present with type, platform, build, and version setters.
  `_WKRemoteWebInspectorViewControllerDelegate` is not a registered runtime protocol, so a host reads its selectors
  from the headers.
- Protocol traffic would cross the app process. This is read from the API shape, not measured. The host passes each
  message as one whole string in both directions. The footprint for a 4 MiB message was not measured. Nothing can
  reach the daemon, so there is no backend to produce one.
- The route does not connect. It would also not bound ingress if it did, by the same API-shape reading. The ruling
  needs a hidden bridge with bounded ingress. M1 showed that route is not bounded. Neither route satisfies the ruling.

### M3: Private API module and compatibility

**Status:** DONE

- One module holds every private WebKit call, and a make check fails when another module reaches private WebKit API
- The startup probe reports each private capability into the capabilities set
- A capability whose name is missing reports off, and its command returns a structured error
- A recoverable private failure returns a structured error; missing or mismatched native methods are never invoked
- The name probes run with the unit tests in milliseconds
- A separate make target runs the behavioral smoke tests
- Unknown build tuples and failed prerequisite checks keep each affected capability off
- The shipped adapter revision and architecture match the smoke-test record
- An inspector-backed command cannot run before readiness; late validation cannot ready a replacement session
- Missing/incompatible registration metadata and recursive malformed values invalidate the session before delivery

**As built:**

Result: the boundary, the probe, the record, and the readiness fixes are built. Every inspector-backed capability stays
off, for the ingress reason, which the probe holds in code. M5 later allows the relay for the connection and the
console only. Every direct capability stays off too, since the record holds only name probes for them and no behavior
driver has run. M4 adds the drivers and the command names. Amended 2026-11-30; see Decision Log.

- The module boundary check is `make check-private-webkit`, and `make check` and `make build` depend on it. It reads
  Swift, Objective-C, and C sources with comments blanked. It flags selector construction from a name that is not a
  plain public literal, underscore selectors in `#selector`, `@selector`, and `@objc(...)`, underscore `func` and `var`
  names that an `@objc` protocol could use, key-value reads and writes with a key that is not a plain public literal,
  `_WK` class names, runtime method, class, and variable calls, and any string equal to an underscore name in the
  module's own selector table. Public literals such as `undo:` pass. A review planted ten shapes in a scratch tree
  that the first version accepted, and each is now a self-test case. The pinned Janet amalgamation is exempt as vendored
  C that `check-janet-vendor` verifies. The C beside it is scanned. Two older test helpers that read the process id
  are exempt by path.
- The content process id read that hang recovery and the debug test hook use now goes through the module. It is not a
  private capability offered to scripts, and it predates this proposal. It stays gated on the selector's name and
  encoding, as before, and does not wait on the record.
- The smoke tests run in the test host that `make test-webkit-smoke` starts, which is the disposable test app the
  decision describes.
- The selector table holds the four direct methods M4 uses. Their encodings were read from the runtime on macOS 26.7.3
  (25G342). The timezone candidate exists on `_WKProcessPoolConfiguration` as `timeZoneOverride`, and nothing here
  shows it applies to one tab.
- The probe reports each capability's availability and the reason when it is off. It does lookups only, creates no view,
  and starts no inspector. An available capability that has a command joins the browser's capabilities set, and M3 has
  no command, so the set gains no name and `BrowserCapabilities.live` equals the shipped set today. The inspector
  connection takes a support token that only the probe mints, so the public entry cannot open a hidden inspector while
  the ingress is unbounded. An internal entry with no token serves the tests.
- The compatibility record is a bundled resource at format 0, capped at 256 KiB. An unknown format, an unknown field,
  or a wrong type turns everything off. Only `make test-webkit-smoke` writes it. This machine's entry records a pass for
  the inspector connection, which the ingress still keeps off, and `unproven` for every other capability. The bounded
  ingress is not a recorded prerequisite, since no driver can prove it. The probe holds it in code.
- The adapter revision is a SHA-256 over a manifest built at run time from the same statics the calls use, plus a
  digest of the BrowserInspector module's own Swift sources. `make update-adapter-digest` rewrites the digest. A unit
  test recomputes it two ways, in Swift and with the script, and fails when any source in the module changed. So an
  edit to the adapter forces a new digest and a smoke run. The digest covers the module, not the call sites in other
  modules. The record's architecture is the compiled slice.
- A running app reads the record only from its own resources folder. A bundle planted beside the app is never read. A
  test host also looks beside its own executable.
- Readiness: a validation that finishes after its session ended, was replaced, or lost its target no longer readies the
  connection. A failed connect ends only its own session. A revalidation that finds a registration mismatch, no page
  target, or an unreadable answer ends the session. A stopped session reports no validated target.
- Every admitted reply and event passes an adapter-owned closed schema before delivery. The schemas were built from
  payloads this WebKit sent for each kind of console call, and a live test replays those kinds. A malformed value, an
  event nobody admitted, or an accepted envelope that does not decode ends the session. A message the ingress gate
  refuses cannot end one. The measurement admission has no schemas and passes only the depth and size caps.
- Known limit: the schema is closed, so a page can end its own inspector session by logging a value whose shape falls
  outside it, and a WebKit point release that adds a field can do the same. "Protocol drift" asks for invalidation on
  invalid data, so the behavior stays. M5 turns the console on, so a watched page can end its own watch this way. The
  controller is told by a `console-watch` event that names the reason. Amended 2026-11-30; see Decision Log.
- Each readiness fix has a regression test that failed on the unfixed code.

### M4: Direct private methods

**Status:** DONE

- Resource-load observation reports each load of a controller tab as a page event, without bodies
- Script evaluation with a user gesture opens a pop-up that untrusted script cannot
- Device-scale overrides apply only to their tab; timezone passes "Timezone scope" or reports unavailable
- Each has a smoke test
- Timezone isolation passes every scenario in "Timezone scope", or the capability stays unavailable
- User-gesture evaluation requires browser input

**As built:**

Result: the four direct commands exist and each has a smoke driver. Resource-load observation, user-gesture
evaluation, and device scale record a pass on macOS 26.7.3 (25G342) for arm64 and WebKit 21624.5.1.11.3. Timezone
records a fail, so it stays off. The check "Script evaluation with a user gesture opens a pop-up that untrusted script
cannot" was half met when this milestone landed. The private call opens a pop-up with the gesture on and none with it
off. Plain run-script opened one too. A follow-up fixed that, and the check now holds for run-script too. See the
Decision Log entries of 2026-11-30 on run-script. The inspector capabilities stayed off for the ingress reason, as in
M3, until M5 allowed the connection and the console. Decisions and reasons are in the Decision Log entry of 2026-11-30
for M4. Amended 2026-11-30; see Decision Log.

- `watch-resource-loads`, `run-gesture-script`, `set-device-scale`, and `set-timezone` are the commands. Each names one
  capability, `browser/resource-loads`, `browser/gesture-script`, `browser/device-scale`, and `browser/timezone`. A
  capability joins the browser's set only when the bundled record passes it for the running tuple. Each handler also
  checks the same report, so a set that lists a name while the report says the call is off still refuses.
- Resource loads are opt in for each controller tab. One `resource-loaded` event reports each completed load, with
  address, method, type, status, content type, whether the cache answered, any error, and the frame. It carries no
  header and no body. It goes through the existing ring and limits, and a flood counts as dropped. A pop-up is never
  watched. The watch ends at run end, on a revoked grant, when the tab leaves the controller, and when the tab closes. A
  view rebuilt during a run takes the watch again.
- The delegate's selectors were read from the runtime by a probe that logs each `respondsToSelector:` WebKit asks.
  WebKit asks for `didSendRequest`, `didPerformHTTPRedirection`, `didReceiveChallenge`, `didReceiveResponse`, and
  `didCompleteWithError:response:`. The adapter implements only the last, so a request start, a redirect, and a
  challenge report nothing.
- A review traced the load's frame and found the private frame getter returns a frame handle, not a frame object. The
  first build read the main flag from the wrong type and never matched a frame. The event now takes `main` from the
  absence of a parent frame, and names its frame by WebKit's frame number, matched to the ID `list-frames` gives. A load
  of a document names no frame, since that document is not announced when its load completes.
- The gesture evaluation takes an expression and not a function body. It does not await a promise, and it does not bind
  arguments. A return statement or a promise result fails. The command wraps the source in a synchronous function and
  copies the result as run-script does, so `run-gesture-script` has no `arguments` field and does not await.
- The gesture driver measured the public calls too. With `javaScriptCanOpenWindowsAutomatically` off, the public
  `evaluateJavaScript` and the public `callAsyncJavaScript` each open one window for a page's `window.open`. The
  private call with the gesture off opens none, and with it on opens one. A throwaway package test then drove
  `run-script` itself, with `window.open` on a controller tab that holds only browser script and the preference off.
  It opened one pop-up tab, and the test was not kept. So run-script carried user activation on this build, and
  `run-gesture-script` added no power over it. This finding is corrected. Run-script now evaluates through the private
  call with the gesture off where the record covers the build, so only `run-gesture-script` and input carry
  activation there. See the Decision Log entries of 2026-11-30 on run-script.
- Device scale reaches one view. A pop-up, another view, and a new view all start at the native scale. It survives a
  cross-origin navigation. The view that is rebuilt during a run takes it again, and the run's end clears it.
- The timezone driver tested the process-pool route and it failed. A pool built with the override gives each view its
  own zone, keeps it across navigation and process reuse, and leaves later user tabs on the system zone. A pop-up
  shares its opener's pool and reported the opener's zone, so the override reaches a tab no controller owns. The
  override is also read when a view is built, so it cannot reach a tab that exists without recreating it, which the
  decision forbids. That second point follows from how the route works. The driver does not measure it, and its record
  detail says so. The per-target protocol route was not tried. No app code builds a pool. `set-timezone` stays in the
  schema and refuses as unsupported, naming `browser/timezone`, even when a test lists the name. The module keeps the
  pool builder for the driver alone. Amended 2026-11-30; see Decision Log.
- Permissions: `browser-network-read` and `browser-emulation` are new kinds at edition 0 with review and policy text.
  `browser-input` moved from edition 1 to 2, so an older approval asks again. The emulation text names device scale
  only, since timezone is off. See the Decision Log.
- One bug turned up outside the milestone's work. A controller's run-script granted the page user activation. It was
  fixed after this milestone, per the Decision Log entries of 2026-11-30 on run-script. `make check` passes,
  including the private-WebKit boundary and the external versions, with no version declared.

### M5: Console and exceptions

**Status:** DONE

- Console messages and uncaught exceptions appear as page events, including only workers admitted by "Effective
  target scope"
- Event volume past the bound drops the oldest events and counts them
- A smoke test covers both
- An event read cannot expose retained console data after its console grant is revoked
- A worker with other clients or uncertain ownership produces no controller-visible data

**As built:**

Result: a controller that holds the new `browser-console` permission watches the console of a tab it opened. Console
messages and uncaught errors arrive as page events, and so do the logs of dedicated workers the page starts after the
watch began. A shared worker, a service worker, and a worker with unknown ownership report nothing. The connection and
the console are the only inspector capabilities allowed over WebKit's relay. The rest stay off for the ingress reason.
`browser/console` records a pass on macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3, arm64.

- `browser-console` is a new permission kind at edition 0, with review and policy text. It names the page's own log
  lines, which may hold a token, and the context menu change. `watch-console` is the one command, under capability
  `browser/console`. It answers at once, and a `console-watch` event reports ready, lost, and stopped. The kinds
  `console-message`, `uncaught-exception`, and `console-watch` are visible only under browser console.
- The inspector route's gate is now a set of capabilities, `PrivateIngress.relayAllowed`, which holds the connection
  and the console. Bulk results stay off for every capability, and no admitted method can return one. A capability
  joins the set only in the milestone that builds its limits. See the Decision Log entry of 2026-11-30 for M5.
- WebKit has no `Runtime.exceptionThrown` on this frontend. An uncaught error, and an unhandled rejection, arrive as
  `Console.messageAdded` with source `javascript` and level `error`. The driver checked both live. A `console.error` is
  a message, since its source is `console-api`.
- A dedicated worker's log arrives wrapped in `Worker.dispatchMessageFromWorker` on the page target. The bridge reads
  `Worker.workerCreated` and `Worker.workerTerminated` on the validated page target to learn which workers are live. It
  forwards a worker's console line only for a live one, with the worker ID. The host keeps its own live set and counts
  an event from an unknown worker as lost. The driver checked that a shared worker's and a service worker's logs never
  reach the page target. A worker that was running before the watch is not tracked, since the frontend announced it
  before the bridge could see it, so it reports nothing.
- The bridge bounds what it forwards: a burst of 256 events and a steady 200 a second. Past the burst it holds the
  newest 64 events or 64 KiB, drops the oldest of them when the queue is full, and sends the rest in order as tokens
  return, so a flood leaves its first lines and its last. Worker start and end reports share the same tokens. It
  reports what it dropped in one message at most every 250 ms, by reason. The host turns that into a stored
  `console-watch` event with `state` `lost`, the `reason`, the `count`, and a `total` since the watch began. The total
  keeps running across a rebuilt view's ready. WebKit's own relay delivered fewer lines than a page logged in a tight
  3,000-line loop. One probe run saw all 3,000 lines, and another saw about 2,620, which is 87
  percent. No count covers the missing lines, so the smoke driver asserts that kept plus counted never exceeds what was
  logged.
- Identical consecutive messages arrive as one message and a stream of repeat-count updates. An update names no
  message, so it is not forwarded and is counted as lost with reason `repeat`.
- A cross-site navigation swaps the page target. The bridge holds up to 64 events and 64 KiB from the new target until
  the host validates it, then replays them. The watch revalidates by itself, up to five rounds, and ends with
  `revalidation-failed` otherwise.
- Every string a page chose is cut where it is first decoded. Text is 1,024 bytes with its full size beside it, an
  argument is 256 bytes, a report keeps 8 arguments and 4 frames, and none carries an object ID. A report past the
  16 KiB forward limit arrives as its size only. Network-sourced messages are not reported. The event size now counts
  nested strings, so a reply of console events stays under the script reply cap.
- A waiting `next-events` call reads the caller's permissions again when it answers. A caller that lost browser console
  while waiting gets no console kind, and a caller left with no kind it asked for fails with `permission-missing`. A
  revoke ends the grant, which fails the wait with `not-owned` and drops the buffer.
- A user who opens Web Inspector on a watched tab ends the watch with reason `user-inspector`. The watch restarts only
  by another `watch-console` call. The run's end, a revoked control, a lost owner, and a closed tab end it too, and
  stopping a watch restores the page's developer extras. While a tab is watched, developer extras are on, so its
  context menu offers Inspect Element. A watch that starts on a view whose earlier watch just closed waits for the
  frontend's fresh load, since WebKit hands back the old frontend view still showing the old document. The connection
  remembers the last frontend of each inspected view for this.
- Not tested end to end: the applet's event for a stopped watch, since no test can open the user's inspector on a view
  without a private call outside the module. The module test covers the handoff, and the applet maps each end by name.
  A page that logs a value outside the adapter's schemas ends its watch as `invalid-message`. The existing session
  invalidation tests cover the end itself, and no fixture makes WebKit send an unknown field.

### M6: Network observation

**Status:** DONE

- Every request and response of a controller tab appears as a page event with its headers
- A script with network read gets a response body within the size limit
- Bodies past the limit are refused with a structured error and never reach the main thread whole
- A smoke test covers a page, a subresource, and a fetch
- Body expiry and eviction never repeat a request; stale run, tab, target, or navigation references are refused
- Concurrent tabs, encoding copies, and queued chunks stay inside the aggregate transfer budget
- An event read cannot expose retained network data after its network-read grant is revoked

**As built:**

Result: a controller that holds `browser-network-read` watches the network of a tab it opened and reads response
bodies. Requests, responses, and ends arrive as page events with their headers. A body comes back under a result handle,
within 2 MiB of text or 8 MiB of anything else, and is refused before anything is fetched when it is over, unknown in
size, or unfinished. WebKit's relay of a body through the app is unbounded ingress, as the user ruled on 2026-11-30, so
the limits sit on what uniterm asks for, keeps, and forwards. `browser/network-read` records a pass on macOS 26.7.3
(25G342), WebKit 21624.5.1.11.3, arm64. The measurements and the best guesses are in the Decision Log entries of
2026-11-30 for M6.

- The console and the network share one hidden inspector for each tab. A second connection would install a second
  bridge into the same frontend and retire the first. The session connects with the registrations of both features, so
  a frontend that lacks one feature's metadata fails both. A tab holds one inspector, and four tabs per run is the
  limit, counting a tab once whatever it watches. The user's inspector ends both watches with `user-inspector`.
- Network events reach the host as projections with fixed fields and caps, never as WebKit's message. The frontend
  reads the size of each body into a request table before any rate limit, so a dropped event still counts. The table
  holds 1,024 requests and evicts the oldest, and a reference to an evicted request expires.
- A request whose request event the frontend never saw has no size a body fetch can trust. This happens for the main
  document of a cross-site navigation, whose request and response go out on a provisional target before it commits. The
  document's end arrives, its request and response do not, and later loads report normally. A load that was already
  running when the watch started is not reported.
- WebKit reports a dedicated worker's loads through the page's own network agent, so they arrive as page requests with
  no worker named. The bridge and the host also accept a wrapped worker report for a live worker. No test produced
  one on this build.
- A WebKit memory-cache hit reports `requestServedFromMemoryCache`. This build made none in the smoke page, so that
  report is covered by its schema and decoder only.
- A body is read by a dedicated transfer, never by the generic send. The frontend checks the request table before it
  sends: tracked, finished, size known, within the limit for its type, no other transfer, and the page target still
  validated. It keeps the decoded bytes for 30 seconds or until released, and checks the decoded size again, since
  Latin-1 text doubles as UTF-8. The host pulls 16 KiB chunks one at a time through the ingress gate and validates each.
  One transfer runs per tab. A transfer timeout is 15 seconds for the first reply and for each chunk.
- WebKit's `responseBodyDecodedSize` overstates a body by whole megabytes at random. An 8 MiB body reported 8, 9, and
  10 MiB across runs. The frontend takes the bytes WebKit received for an unencoded response, and the larger of its
  own counts for an encoded one. A response whose headers it did not see counts as encoded. A size may run over and
  never under.
- WebKit's inspector refuses a message id past 2^31, so the body transfer's ids sit under it. The first build used
  larger ones, and `getResponseBody` never answered.
- A text body of control characters costs six times its size in the relay. That is why text has the lower limit. See the
  Decision Log. Only a fetch or an XHR with a binary content type takes the 8 MiB limit, since WebKit returns a script
  or a stylesheet as text whatever the page declared. A size of zero and a size from a cache are never trusted.
- The body's result handle is reserved against the run's 32 MiB at twice the body's size, for the frontend's copy and
  the host's assembly. It shrinks to the actual size when the frontend releases its copy. The result store's reserve
  and complete now count a pending slot's reservation, and a finishing slot does not count its own.
- A reference binds the controller, the view, the page, and the watch that reported the request. Stale references, from
  another tab, an earlier page, an earlier view, or an earlier watch, are refused before the frontend is asked. A cut
  or a lost watch cancels the transfer, and its handle fails with `bridge-ended`.
- `browser-network-read` moved from edition 0 to 1, so an approval from before asks again. Its sheet and policy text
  name headers with cookies and authorization, bodies with their limits, and the Inspect Element menu change.
- Not tested end to end: a wrapped worker report, a memory-cache report, and the user opening Web Inspector in the
  middle of a transfer. A session test covers the handoff for both watches, and an applet test stops the watch in the
  middle of a transfer.
- Existing documents that now disagree with the code are listed in the Decision Log entry of 2026-11-30 for M6.

### M7: Network control

**Status:** DONE

- A script intercepts a request and lets it continue, changes it, or answers it with a mock
- Cache control applies to the controller tab only, and so does throttling on a WebKit whose protocol has
  `Network.setEmulatedConditions`. Throttling is unavailable on this build. Amended 2026-11-30; see Decision Log.
- Interception rules end with the run
- A smoke test covers each
- An unanswered interception continues unmodified within 30 seconds under a host-owned timer; late answers fail
- Stop, revocation, tab/view replacement, and bridge loss release pending interceptions and remove rules and cache
  overrides, and throttling where it is offered, without replaying a request. Amended 2026-11-30; see Decision Log.
- Shared targets and other tabs retain their settings when controller network state is reset

**As built:**

Result: a controller that holds the new `browser-network-control` permission holds, continues, changes, mocks, and
fails the requests of a tab it opened, and turns that tab's cache off. Throttling is built as a command that refuses.
This WebKit's inspector protocol has no command that slows the network. The user ruled on 2026-11-30 that throttling is
offered only where the protocol has one, and is unavailable here, so the amended checks hold.
`browser/network-control` records a pass on macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3, arm64.
`browser/network-throttle` records a fail, with the missing command in its detail. The hidden frontend runs on storage of
its own. The measurements and the best guesses are in the Decision Log entries of 2026-11-30 for M7.

- Throttling is unavailable. `set-network-throttle` stays in the schema under `browser/network-throttle` and refuses as
  unsupported, naming the capability, even when a test lists it. The smoke driver reads the frontend's registry and finds
  no `Network.setEmulatedConditions` or other throttling command. Older WebKits had one, and a later one may return it.
  A revisit hook sits under "Throttling".
- The hidden frontend's storage is its own. WebKit builds the frontend on the default persistent data store and
  `_WKInspector` offers no other, so a script that runs at document start replaces `localStorage` and `indexedDB` with
  memory-only ones, before any frontend script. The connection reloads the frontend once when the script missed its first
  document, and refuses to connect when the replacement is still not in place. This ends the leak of the user's Disable
  Caches choice, Local Overrides, and stored breakpoints into a controller's tab. A rule that repeats a user override is
  no longer refused, since the hidden frontend holds none. It also stops the controller's writes reaching the user's
  inspector.
- A page's `debugger` statement paused a watched page, brought the frontend's window up, and ended the watch as a user
  inspector. Separate storage did not stop it, since pausing on a debugger statement is the frontend's default. The
  bridge now sends `Debugger.setBreakpointsActive(false)` for each validated target and a reset gives the frontend's own
  setting back. That covers stored and special breakpoints too. M8 will need to lift it for a debugging controller.
- The seven commands are `add-interception`, `remove-interception`, `continue-request`, `mock-response`,
  `fail-request`, `set-cache-disabled`, and `set-network-throttle`. There is no start command. The first rule or cache
  call on a tab opens the shared hidden inspector, and the work waits for it. A `network-control` event reports `ready`,
  and later `rule-ready`, `rule-failed`, `lost`, `expired`, `answer-failed`, `cache-ready`, `cache-failed`,
  `reapplied`, and `stopped` with a reason. `browser-network-control` is a new kind at edition 0, with review, policy, and Janet text.
- The frontend answers every interception itself, so the bridge consumes the ones that match a rule and the frontend
  never sees them. The frontend continues every one the bridge does not take. A held request is a `network-intercepted`
  event with a reference, and waits for the host. WebKit needs no `setInterceptionEnabled` from the bridge, since the
  frontend turns it on when it connects.
- A rule applies only once WebKit holds it, so a request sent right after `add-interception` can pass. The first version of
  most tests hit this. The `rule-ready` event is how a script waits. A command that changes state answers at once, so the command
  cannot wait for WebKit.
- Every answer returns at once and WebKit's outcome arrives later as an event. A request gone by then is `answer-failed`.
- The host's 30-second timer runs on an injected clock. At the deadline the request continues unmodified, an `expired`
  event names it, and a late answer is refused. The frontend has its own fallback at 40 seconds, in case the host never
  comes back.
- Reset removes the bridge's rules, continues every held request at its stage, and returns the cache to the frontend's own
  setting, then reports. It never sends `setInterceptionEnabled(false)`, and never writes the frontend's settings or the
  user's stored overrides. The connection's retirement refuses while control state remains, so a cleanup that cannot reset
  ends `cleanup-failed`. Stop, a revoked grant, the run's end, the user opening Web Inspector, and a closed tab all reset.
  A held request is released once and never replayed, which the server's request log shows for each of them.
- A replaced view ends control and tells the controller with `stopped` and the reason `view-replaced`. A cross-site
  navigation inside one view swaps the page target, and the bridge puts the rules and the cache setting on the new
  target. The old target's held requests are lost and reported.
- Cache control sets `Network.setResourceCachingDisabled` on the controller's page target. A sibling view of the same
  store keeps its cache, and so does a pop-up. The setting lives only while the frontend is connected. When the last
  watch or control on a tab ends, the frontend closes and WebKit returns the page to caching.
- The 30-second deadline, the frontend's 40-second fallback, a reset the frontend never confirms, a reset that reports
  failures, and a tab closed with a request held each have a test. A held request that was answered or expired is
  forgotten past 256 entries, and a removal WebKit refuses keeps its rule, is reported as `rule-failed`, and is removed
  again by the reset. An address past 2,048 characters is not matched and continues. After a cross-site swap, requests
  pass unheld until `reapplied`.
- Not tested end to end: a second client of a shared service worker, and the worker's own fetch through a rule. A
  dedicated worker's fetch was measured as not held. No test opens a service worker.

### M8: Debugging

**Status:** DONE

- A script sets a breakpoint, receives the pause as an event, and resumes
- A profile returns within its size limit, and a heap snapshot is refused as unsupported. Amended 2026-11-30; see
  Decision Log.
- CSS matched rules return for a node
- A paused page follows the rule settled under "A paused page"
- A recurring breakpoint cannot re-pause the page after deadline or user recovery
- The pause timer and pane controls work while the controller stops reading events
- Debugger effects cannot pause another tab or shared worker; user-gesture evaluation actions require browser input.
  A tab with a pop-up, or that is one, is refused. Amended 2026-11-30; see Decision Log.

**As built:**

Result: a controller that holds the new `browser-debug` permission debugs a tab it opened. It sets breakpoints, reads a
pause as an event with its frames, steps, resumes, evaluates in a paused frame, reads the CSS rules that match an
element, and profiles the page for up to 5 seconds. A pause lasts 30 seconds at most. The host's clock resumes the page
at the deadline, removes the breakpoints, and keeps debugging off until the controller starts it again, so a recurring
breakpoint cannot pause the page a second time. The pane covers a paused page with a card that offers Resume and Stop,
and a paused tab in the background shows a marker. A heap snapshot is built as a command that refuses. `browser/debugger`,
`browser/css-rules`, and `browser/profiler` record a pass on macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3, arm64.
`browser/heap-snapshot` records a fail, with its reason. The measurements and the best guesses are in the Decision Log
entries of 2026-11-30 for M8.

- `browser-debug` is a new permission kind at edition 0, with review, policy, and Janet text. It names the pause, code
  run in a frame as the page, the profile, the rules, and the Inspect Element menu. Event kinds `debugger-paused`,
  `debugger-resumed`, and `debugger` are visible only under it. The relay allows `browser/debugger`,
  `browser/css-rules`, and `browser/profiler`, and a profile is the second capability that may read a bulk result.
- The bridge consumes every `Debugger` and `ScriptProfiler` event, so the frontend never sees a pause and never calls
  `bringToFront`. A pause the controller did not cause is resumed at once and counted in a `foreign-pauses` event.
  That covers a page's `debugger` statement, a pause of a dedicated worker, and a pause on a target the bridge has not
  validated. The probe saw the frontend's window stay hidden under a page that paused itself every 50 ms. The bridge
  also replaces the frontend's `bringToFront` with a counter while it runs. The guard that M7 added,
  `Debugger.setBreakpointsActive(false)`, is lifted by `watch-debugger` and put back by every recovery and reset, and a
  reset gives the frontend's own setting back.
- Ownership of a pause is decided in the frontend, never by the page. A pause is the controller's when its reason is
  `Breakpoint`, when it asked for a pause or a step, or when it asked to stop on exceptions. Every other pause resumes.
  A breakpoint has no condition and no action, since either would run page code.
- The host's 30-second timer runs on an injected clock and starts at the first pause of an episode. A step keeps the
  episode, and a pause after the controller's own resume starts a new one. The frontend has its own fallback at 40
  seconds. The timer and the pane never wait on the controller, and the tests show that with a controller that reads
  nothing. A recovery asks the frontend to resume, remove the breakpoints, give the exception setting back, and turn
  breakpoints inactive. It waits for the frontend's report, and an unconfirmed one ends the debugger with
  `cleanup-failed`, which the pane shows as a stopped card with an explicit Reload. Nothing reloads on its own.
- Resume in the pane does what the deadline does. Stop ends every inspector feature of the tab, console and network
  too, with the reason `user-stopped`. A user's own page load on a paused tab resumes it first. A paused tab is not
  counted as hung.
- A reset has a scope. A feature that ends puts back its own state only, so ending the debugger never removes a network
  rule, and ending network control never resumes a page.
- Evaluation wraps the expression in a direct `eval` inside an arrow function in the frame. The wrapper returns one
  tagged string, so no object of the page's leaves it. A string over 4,096 characters reports its length. With
  `gesture` the page sees user activation, which needs browser input as well. No breakpoint action exists, so the
  second gesture path is closed.
- Matched rules come from the frontend's own document node, a `DOM.querySelector` for the selector, and
  `CSS.getMatchedStylesForNode`, all inside the bridge. The reply is cut to 32 rules with 24 properties each and 40 KiB.
  The limits sit under the host's validation caps on nodes and bytes, so they are lower than first planned.
- A profile is built by the bridge. It asks for samples, compacts them to a frame table and index lists, refuses one
  past 8 MiB with `too-large`, and sends the rest to the host in chunks through the body transfer. The frontend checks
  the length of WebKit's message before it parses it. WebKit relays the whole message through the app before that
  check, so the cap bounds what is kept and forwarded and not the relay. The relay cost is measured in the Decision
  Log. The bridge consumes the profiler's events, so the frontend's timeline never starts a capture, and it refuses a
  profile while the timeline is capturing.
- `take-heap-snapshot` stays in the schema and refuses as unsupported, naming `browser/heap-snapshot`. No code sends
  `Heap.snapshot`. The smoke driver measured one on a small fixture page and records the capability as failed.
- A pause freezes every page of its page group, which a pop-up shares with its opener. The probe measured it. Pausing
  an opener stopped its pop-up's timers in every run. The probe's views of the same process pool and of another pool
  read as running in some runs and as still in others, so the probe does not show that unrelated views are isolated.
  Only the pop-up case is claimed. A pop-up belongs to no controller, so `watch-debugger` refuses a tab that has a
  pop-up or is one, with `shared-page-group`, and a pop-up that appears while a tab is debugged ends debugging as a
  recovery does.
- Shared worker, measured: two pages of one site on one store and pool used one shared worker. A pause of the first
  page did not stall the worker, which answered the second page, and a breakpoint at the worker's own script never
  paused. A page-target debugger cannot pause or stall a shared worker of the same site in this harness. A service
  worker was not measured, since the harness registers none.
- A step does not send a resumed event. A step over the last statement of a function pauses at its closing brace with
  the reason `other`. A step that leaves the outermost frame pauses at the next statement the page runs, with the
  same reason, and sends no pause when the page runs none. The frontend counts a step as settled when no pause
  arrives in 2 seconds. It then reports the page as running, which ends the episode so no deadline recovery fires for
  a page that runs free, and it stops treating a later pause of the page's own as the controller's. The settle time
  is policy.
- A worker's pause arrives wrapped on the page target. Every such pause resumes, tracked worker or not, and the
  resume's reply is routed back, so a worker that pauses in a loop leaves no callback behind. The same holds for a pause
  on a target the bridge has not validated.
- A call that waits for the debugger to start, such as matched rules or a profile, holds a handle. When the wait ends
  without the debugger, by Stop, a revoke, a replaced view, or a failed connect, the handle fails with the stop reason,
  and a profile's slot and reservation free.
- Every navigation the user makes, by address, Reload, Back, or Forward, resumes a paused page first and clears the
  stopped card. A controller's own navigation does not.
- Not tested end to end: a pause that is too large to parse, a wrapped pause of a worker past the worker cap, and the
  stopped card after a failed recovery. The stopped card has a package test of the view and no UI test, since only a
  hostile page produces it.
- The profile relay is not bounded, and the cap is 5 seconds. No protocol option limits a profile's depth or its
  samples, so the cost grows with the page and linearly with the duration. Measured in the smoke driver on a debug
  build, against a page that recurses 8,000 deep for 40 ms of every 50: a 1.5 second profile sent a message of
  39,034,108 characters through the app, past the frontend's 32 Mi limit, which refused it. The app's footprint grew
  130 MB at its peak, and its main actor stalled for 67 ms. At the 5 second cap no profile was delivered in 23
  seconds, with the app's main actor stalled for 12 ms and no growth in the app, since the work sat in the page's
  process. A busy page of 1.5 seconds gave 22 KB, +3 MB, and an 8 ms stall. See "ADR Deviations".
- Existing documents that now disagree with the code are listed in the Decision Log entry of 2026-11-30 for M8.
- A final review found that `evaluate-on-frame` never marked its tab as scripted, and made it need `browser-script` as
  well. See the Decision Log entry of 2026-12-01 for the final review.

### M9: Raw protocol passthrough

**Status:** DONE

- An admitted raw command sends one scoped protocol message and returns its reply under a result handle, since it may
  change the page and so answers at once; unknown effect scopes are refused. Amended 2026-12-01; see Decision Log.
- A controller without browser inspector raw gets a structured error
- An oversized or malformed raw reply is refused with a structured error
- Raw floods cannot exhaust typed/control ingress or evict typed history through raw retention
- Raw read replies fit the serialized wire limit and preserve the cursor for unread events
- A pending raw read rechecks its grant and session at completion; subscription churn releases all quota
- Nested raw messages cannot address other tabs, origins, global storage administration, or unknown targets
- Stateful raw methods without verified session reset are refused before effects

**As built:**

Result: a controller that holds the new `browser-inspector-raw` permission sends the admitted inspector protocol
commands to a tab it opened, reads the replies, and reads the raw events the tab raises. The permission is at edition
0. Its review text says what raw reads, that page code and page edits need `browser-script` as well, what page code can
do (write the origin's storage and cookies, send requests, and navigate, and what it wrote or sent stays after the
run), and that raw never pauses, intercepts, sets breakpoints, or captures. `browser/raw-inspector` records a pass
on macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3, arm64. Four commands carry it: `watch-raw`, `raw-subscribe`, `send-raw`,
and `next-raw-events`. The measurements and the best guesses are in the Decision Log entry of 2026-12-01 for M9.

- The table, `InspectorRawAdmission`, names every one of the 239 commands the shipped frontend registers for the page
  target, and the two `itml` commands. 67 are admitted: reads of the DOM, CSS, layers, canvas, animation, network
  certificates, resource search, IndexedDB and DOM storage of the main origin, `Runtime` reads and releases, edits of
  the DOM and style sheets, and the calls that run page code or make objects. The canvas and layer image reads are
  refused as a capture. A call that runs page code or edits the page needs `browser-script` as well, and is refused as
  permission-missing without it, by the host and again by the frontend. Every other command is refused with a
  class: `frontend-owned`, `typed-route`, `unbounded-bulk`, `shared-scope`, `no-reset`, `user-visible`,
  `navigation-or-capture`, or `unmeasured`. A command the table does not name is `unknown` and refused. A unit test
  compares the table with a snapshot of the registry, and the smoke driver compares it with the live one. The table,
  each admitted command's signature, the event rules, and the limits are hashed into the adapter revision. The bridge
  carries the same table and checks it again before it sends. A signature that drifts fails raw readiness only, with
  the commands it names, and the console, network, and debug features of the same session go on.
- The generic `send` is untouched. Raw has its own operation, ids between the body transfers and the bridge's control
  ids (at most 16 million per bridge), in-flight cap of 4, subscription set of at most 32, event lane (burst 128, 64 a
  second, a queue of 64 events or 128 KiB that drops its oldest), and reset scope. A reply that fails parsing or the
  host's bounded check fails only its own call, as `invalid-reply` or `too-large`, and the session lives. Raw calls are
  at most 4 of the host's 256 pending commands, and a flood of 5,000 logs left the typed lane its 334 events while the raw
  lane counted 4,804 as `rate`.
- Contexts and objects are confined in the frontend. A `contextId` must be a context of type `normal` in a frame of the
  main frame's origin, so uniterm's content worlds, which are of type `user`, are refused, and so is a cross-origin
  frame. An `objectId`, a `promiseObjectId`, a `functionId`, and each `objectId` in the `arguments` of `callFunctionOn`
  must read exactly `{"injectedScriptId":N,"id":M}` with N such a context. Anything else is refused as
  `object-refused`, so an unknown format fails closed. An object id or a style sheet id must also be one that a raw
  reply or event handed out, or the call is refused as `not-issued`, so the ids that the frontend and the typed
  debugger hold are out of reach. A `frameId` must be a frame of the main origin, and the resource tree and the style
  sheet list leave other origins' entries out of their replies. `Debugger.evaluateOnCallFrame` is refused as a typed
  route, so no call frame id is accepted. A script id is never accepted either, since the three commands that take
  one are `unmeasured`. A worker call names a live dedicated worker the bridge tracks and only the `Runtime`
  commands.
- A call that creates objects uses the group `uniterm-raw` whatever it sends. Ending raw, and any reset that covers it,
  releases the group on the page and on each worker a call touched. A test shows an object that no longer answers
  after the reset, while the session stays open. `includeCommandLineAPI` and `saveResult` are refused. A user gesture
  needs `browser-input`. Storage commands need the main frame's origin, and `IndexedDB.requestData` takes at most 100
  results a page. No breakpoint is admitted, since the typed commands own that effect. `DOM.getDocument` is answered
  from the document the frontend holds, since a raw call that WebKit answered would rebind the tree.
- `send-raw` answers with a handle at once, since the dispatcher lets only a command with no effect wait. A record of
  kind `result` in the raw ring names the handle, and `read-result` reads the JSON under `browser-inspector-raw`,
  checked at each read. The Janet helper `await-raw-result` waits on that record and reads the handle with
  `read-result`, so the two are one path. A reply up to 16 KiB is inline. A larger one waits in the frontend and the host pulls it in
  16 KiB chunks, up to 8 MiB, in the one body slot. The slot is shared with typed bodies and profiles, which preempt
  a raw result that waits, and the raw call fails as `preempted`. The call reserves 64 KiB of the run's 32 MiB and raises
  the reservation to twice the size once it is known. A reply past 8 MiB, or past 32 Mi characters, is refused with its
  size.
- The bound applies after WebKit's relay, as it does for bodies and profiles. WebKit sends the whole result through
  the app before the frontend can measure it, so the limits bound what is kept and forwarded and not the relay. See the
  Decision Log for the measured cost.
- Raw events have a ring per run, tab, and bridge session, separate from the typed buffer. It holds 1,024 records or
  1 MiB, at most 16 KiB each, and 8 MiB for the run. A record that is larger, or would pass the run, is counted as
  `oversized` or `run-limit` and never stored. The frontend counts what its lane drops as `rate`, `oversized`, or
  `unsubscribed`. The ring counts what it evicts. A read fits the script reply limit and leaves what does not fit behind
  the cursor. One read waits per tab, and it checks the permission and the session again when it completes. A restart
  begins a new generation, and an old cursor is refused. The run's end, a revoke, a replaced view, the tab closing, the
  user's inspector, Stop in the pane, and `watch-raw` false each discard the ring and fail the waiting read.
- Raw events never carry the target and worker wrappers, the inspector and tracking events, or the interception events.
  A copy of each other event reaches raw before the bridge consumes it, so a pause the controller caused is also
  visible to a controller that holds raw.
- A call that runs code or changes the page makes the tab count as scripted, so the tab is rebuilt when the run ends.
- Preemption is tested in two halves: the host drops a waiting raw transfer when a typed read starts, and the frontend
  drops it when a profile starts. A typed body read in the frontend shares that code and is not run on its own. The
  user's inspector ending raw with calls waiting is tested against a real inspector.
- Not tested end to end: a worker reply past the frontend's 128 KiB frame parse limit, which the frontend drops and the
  call then times out, and the 8 MiB aggregate with a real run (the unit test injects a small one).

Changed by the user on 2026-12-28; see Decision Log.

## Decision Log

- 2026-11-11: Drafted from the findings note `spec/reports/20261111-wkwebview-automation-vs-cdp.md`, after UTERM-019.
  The user chose typed commands plus a raw escape, five permissions plus raw, and one private module with a make
  check. The user set the fallback order: the bridge, then `webinspectord`, then direct private methods. A uniterm CA
  proxy comes last, since the user is wary of installing one.
- 2026-11-11: Placing user-gesture script under browser input was a best guess in the permission options. The user
  chose that option. The "Isolation" points come from the ADR check. The user approved the outline that listed them.
- 2026-11-11: ADR check: ADR-07 and ADR-08 need the frontend's process and the main thread's load addressed, which
  "Isolation" does. ADR-09 shapes "Permissions". ADR-01's pattern shapes "The private API boundary". Possible ADR
  candidate: private WebKit as a dependency, mirroring ADR-01. A related "no private API in shipping code" candidate
  was declined before, so it is not raised.
- 2026-11-11: Review start: 9 milestones, 9 settled decisions, 7 risks, no `**Live after:**` lines or row gates; out
  of scope: user-owned tabs, a new helper process, restored inspector state, and a TLS proxy without a separate
  decision. Proposal at commit `Draft the inspector bridge for controller tabs`. The user requested autonomous
  review and one commit at the end.
- 2026-11-11: (autonomous, addition) Untested macOS builds: enable private capabilities only for a bundled passing
  macOS/WebKit/architecture/adapter tuple, with local name and ABI checks. Adds release-maintained compatibility
  records; smoke tests run in a disposable test app. Converged in one pass.
- 2026-11-11: (autonomous) Timezone scope: require demonstrated tab-only behavior with shared storage unchanged, or
  report unavailable. Converged in 1 pass.
- 2026-11-11: (autonomous) A paused page: combine a 30-second absolute deadline, immediate pane recovery, and
  cleanup independent of the script. Converged in 1 pass.
- 2026-11-11: (autonomous) Response bodies: fetch by scoped reference and transfer bounded chunks within existing
  wire limits; share the path with profiles, heap, and raw results. Converged in 1 pass.
- 2026-11-11: (autonomous) Web Inspector on a controller tab: yield the hidden bridge to the user after cleanup;
  reject old-generation work. Converged in 1 pass.
- 2026-11-11: (autonomous) Raw events: use a separate bounded ring, independent cursor and drops, and reserved
  typed/control admission. Converged in 2 passes.
- 2026-11-11: (autonomous) Protocol drift: keep startup support local and immutable; validate full curated schemas
  and live readiness per session. Converged in 2 passes.
- 2026-11-11: Coherence review: routed abandoned-interception recovery to M7 and permission rechecks on retained
  typed events to M5/M6. Opened effective target scope and native private-call failures for design review. Added
  risks for shared targets, native crashes, compatibility-record availability, host ingress, and the in-flight
  foundation.
- 2026-11-11: (autonomous) Native private-call failures: replace unconditional crash recovery with recoverable
  errors and an explicit bounded ADR-07 native-call exception. Converged in one pass. Final gate approval is pending
  for the guarantee change and medium-likelihood/high-impact native crash residual. M3 and the compatibility risk
  are amended.
- 2026-11-11: (autonomous) Effective target scope: admit methods only with established effect scope and teardown;
  validate nested targets and exclusive worker attribution. Converged in one pass. Narrows blanket raw/worker
  coverage; final gate approval is pending. This does not change the browser's shared website data store.
- 2026-11-11: Reopened Protocol drift once: upstream InspectorBackend registrations retain shallow request
  signatures and reply/event names, not complete referenced schemas. The prior requirement to inspect complete
  loaded definitions needs a realizable validation contract. Source: WebKit's InspectorBackend.js, checked
  2026-11-11.
- 2026-11-11: Format correction: M1/M2 name connection-adapter implementation slices with their existing proof
  checks, rather than design-only spikes. Fallback failure leaves later milestones NOT STARTED pending a user
  decision; `deferred` is a proposal status, not a milestone status. No milestone was dropped or deferred.
- 2026-11-11: (autonomous) Risk review: the five new risks use explicit mitigations. Native trap likelihood remains
  medium conservatively because no in-process containment proof exists; the residual goes to the final gate.
- 2026-11-11: (autonomous) Risk review: recorded both app/helper skew directions and both adapter/WebKit directions.
  Unsupported meanings fail before effects; no new wire frame, saved reference, or deployment ordering is
  introduced.
- 2026-11-11: (autonomous) Protocol drift re-settled: compare available live registration metadata and recursively
  validate actual messages against adapter-owned schemas. Full live reply/event types are not assumed. Converged in
  one pass on WebKit source evidence; the complete-schema introspection requirement is replaced, not deferred.
- 2026-11-11: ADR candidate (cuts across the system): unstable private WebKit details stay behind a uniterm-owned
  boundary for every caller. Declined: the user chose no ADR on 2026-11-11. Architecture: browser and future
  integrations must obey the boundary.
  Decision: one enforced module owns private API. Record: the boundary holds whichever transport succeeds.

- 2026-11-11: Coherence review converged in two whole-proposal passes: one full review and one re-check. The re-check
  found no design defects or further additions. Protocol drift reopened once on new source evidence and re-converged.
  Sixteen grouped implementation findings are covered by checks in M1 and M3-M9: compatibility prerequisites, session
  generations, host ingress, bulk accounting, inspector handoff, raw admission, reply bytes/cursors, pending raw reads,
  repeated pauses, timezone isolation, abandoned interceptions, retained-event permissions, nested/shared targets,
  metadata/value validation, input authority, and frontend message origin. No milestone or deployment gate was added.

- 2026-11-11: Review gate: kept all decisions. The user kept the compatibility-record addition, approved narrowed
  raw/worker coverage, and approved the bounded native-call exception and its residual app-crash risk. Nothing reopened.
- 2026-11-11: The user accepted the proposal and declined an ADR. Acceptance does not schedule any milestone.
- 2026-11-11: Risks amended: the capability-name mitigation said the names follow `uniterm/api-version`. UTERM-019
  settled append-only names instead, with no schema bump. UTERM-019 "Result encoding" also settled the byte type that
  carries this proposal's 16 KiB body chunks, which a 4096-byte script string could not.
- 2026-11-21: Amended "Effective target scope" and the M4 user-gesture check. ADR-12 was retracted on 2026-11-20, and
  UTERM-037 applied that to the browser's remote commands. A program's operation is the same operation as the user's.
  The text said "Navigation, scheme, focus, and native-handoff safeguards still apply through raw commands", and M4
  said user-gesture evaluation "obeys the focused-pane restriction". UTERM-019 no longer restricts input to an unfocused
  pane, so that clause is gone. The raw-command safeguards no longer name focus. They name the scheme and handoff
  rules every tab follows. (work-queue best guess)
- 2026-11-22: Scheduled as UTERM-020 M1-M9 in queue.md.
- 2026-11-27: Brought in line with UTERM-063 at the user's direction. The skew paragraph said an old helper or app
  "refuses an unsupported wire/API/schema or permission version before effects", and that a wire change "takes the
  existing version handshake and rejection rule in both directions". External versions stay at 0 and carry no
  handshake offer, so it now says an unknown name is refused by name and a changed meaning takes a new name. The
  "Versioned contracts" decision said the new contracts "use UTERM-019's versioned browser schema, descriptor, and API
  contracts". It now says UTERM-019's contracts, which stay at version 0.
- 2026-11-28: Amended the bulk-result paragraph for UTERM-019's M6 amendment, which moved snapshots to UTERM-054's host
  capture. It said this proposal "does not decide how UTERM-019's snapshots, PDFs, or JavaScript values work". It now
  names UTERM-054's host capture for snapshots, and leaves PDFs and JavaScript values to UTERM-019. (autonomous)
- 2026-11-30: M1's ruling on the next step, given in advance at the work-queue plan. If the hidden bridge connects
  without a window, its frontend JavaScript runs outside uniterm's process, and host ingress is bounded, M2 is dropped
  and M3-M9 run. If the bridge fails, M2 runs. If both routes fail, M3 and M4 run and M5-M9 wait for the user, per
  "Fallback order". The Isolation and ingress stops still apply.
  **Decided by:** user
- 2026-11-30: M1 results and amendments. The hidden bridge connected with no window and carried one command, its
  reply, and one event. The frontend ran in its own process, neither the app's nor the inspected page's. The ingress
  measurement failed the ruling's third condition. A Runtime.evaluate that returned a 4 MiB string raised the app
  process's peak footprint by about 16 MB. A 16 MiB result raised it by 60 to 80 MB. The same 16 MiB through the
  public script API raised it by about 28 MB. A command whose result was small raised it by about 0.1 MB, though the
  page built the same 16 MiB string. The adapter's own callbacks stayed under 1.4 KB, since the frontend sliced. Bulk
  results are off. The ruling needs bounded ingress, so it does not drop M2. M6 and M8 stop for a design decision.
  Amended "Response bodies" from "M1 measures whether" to the measured result. Two kept decisions are not reworded.
  "Web Inspector on a controller tab" says the user inspector opens after bounded cleanup confirms. WebKit shows the
  window as the open happens, so the adapter cannot hold it. "Effective target scope" says enabling instrumentation
  requires the check. The shipped frontend enables its own domains at connect, so the adapter cannot gate those. The
  run recorded a `**Pending override:**` under each, with its recommended wording, and awaits the user's answer.
  Amended "Permissions" and the References entry from ADR-09 to ADR-14, since ADR-14 superseded ADR-09. A
  stale-reference correction only. (autonomous, override pending)
- 2026-11-30: M2 result and the ruling's branch. The hidden bridge connected, but it failed the ruling's
  bounded-ingress condition, so the run counts it as failed. The remote-inspector route does not connect.
  `webinspectord` refuses the debugger service for want of
  `com.apple.private.webinspector.remote-inspection-debugger`. A probe ad-hoc signed with that entitlement was killed
  at launch. Only that one signing was tried. The route's ingress was read from the headers and the class list, not
  measured. It would pass whole protocol messages through the app process. The ruling of 2026-11-30 applies its "both
  routes fail" branch. M2 adds no code. M3 and M4 run. M5 through M9 stay NOT STARTED until the user decides what to
  defer or redesign, with the bulk-result decision from M1 among them. The ruling's Isolation and ingress stops still
  apply. "Fallback order" item 2 is unchanged. The verified result lives in M2's As built block. Amended M2 from
  "Implements the alternate connection route only if M1 shows the hidden bridge cannot work" to a recorded proof,
  since the ruling answered the next-step check in advance and M1 showed ingress is not bounded. (autonomous)
- 2026-11-30: M3 best guess (work-queue best guess). The capabilities reply gains no field that lists what is
  unavailable. That field would add to UTERM-019's reply, which this proposal does not own. The probe's reasons stay in
  the module and travel in the message of a structured error.

- 2026-11-30: M4 best guesses (work-queue best guess). None of these reword a decision.
  1. Resource-load observation sits behind `browser-network-read` at edition 0, and its text covers the metadata of a
     load only. M6 moves the edition when headers and bodies join. Observation is opt in for each controller tab, since
     an always-on report would push navigation events out of the 256-event ring. The event kind is `resource-loaded`.
  2. User-gesture evaluation needs both `browser-script` and `browser-input`. The schema requires script, and the
     handler requires input. `browser-input` moved from edition 1 to 2 because its meaning grew by "run script with
     your activation". UTERM-019 states edition 1 for that kind. UTERM-019's "Superseded in part by UTERM-020"
     entry records the change.
  3. `browser-emulation` is a new kind at edition 0. Its consent and review text name device scale and omit timezone,
     since timezone is off. A later build that turns it on moves the edition.
  4. One command carries each capability, with the names `watch-resource-loads`, `run-gesture-script`,
     `set-device-scale`, and `set-timezone`, each under one capability name of at most 32 bytes. Device scale takes 0.5
     to 4, and 0 clears it.
  5. Timezone recorded `fail` on macOS 26.7.3 (25G342). The process-pool route gave each tab its own zone but a pop-up
     shared the zone of its opener. A tab that exists cannot take a pool without being recreated, which follows from the
     route and is not measured. The protocol route was not tried, since the inspector is off. Per "Timezone scope" the
     capability is unavailable, no app code builds a pool, and nothing is recreated.
  6. The gesture driver found that the public `evaluateJavaScript` and `callAsyncJavaScript` both give a page user
     activation on this build. A throwaway test drove `run-script` itself and it opened a pop-up too. The user decided
     that question later. See the entries on run-script below.
- 2026-11-30: "Effective target scope" takes the wording the work-queue run recommended. The owned-target check covers
  every command the adapter sends. The shipped frontend enables its own domains when it connects, on the one page
  target the inspector was built for. M1 measured that the adapter cannot gate that enabling.
  **Decided by:** user
- 2026-11-30: M5 through M9 build on the hidden bridge. Neither route bounds host ingress. The bridge passes whole
  protocol results through the app process, and `webinspectord` refuses third-party debuggers. The public
  `evaluateJavaScript` that `run-script` already uses raised the app's footprint by about 28 MB for a 16 MiB result. So
  WebKit's relay counts as unbounded ingress, and uniterm bounds what it keeps and forwards instead. Bulk calls get
  explicit size limits. This relaxes the bounded-ingress condition in the ruling on M1's next step. Each limit is
  decided in the milestone that builds it. It also answers the bulk-result stop for M6 and M8 from M1's results.
  **Decided by:** user
- 2026-11-30: "Web Inspector on a controller tab" takes the wording the work-queue run recommended. WebKit shows the
  user's window as the open happens, so the adapter cannot hold it until cleanup ends. Admission stops when the window
  appears, and bounded cleanup follows. The user's inspector still takes precedence.
  **Decided by:** user
- 2026-11-30: A controller's run-script no longer gives the page user activation. Where the bundled compatibility
  record covers the running build, run-script evaluates through the private evaluate with the gesture flag false. Where
  the record does not cover the build, run-script also requires `browser-input`, and is refused with an error that names
  it when the controller lacks it. UTERM-019 "Trusted input" then holds on every build. The user combined the private
  no-gesture call with the browser-input fallback. **Decided by:** user
- 2026-11-30: Amended M4's As built text, the "Direct private methods" bullet for the evaluate selector, and M4's best
  guess 6. They said or implied that plain run-script carries activation, and that no path other than
  `run-gesture-script` evaluates without it. Both are corrected by the decision above. (work-queue best guess)
- 2026-11-30: How the run-script decision was built (work-queue best guesses). None of these reword a decision.
  1. The private evaluate does not await a promise, so a run starts the async function through it and reads the outcome
     with later private no-gesture calls. The outcome sits in a closure behind a random name on the frame's `window`,
     as a property that is neither writable nor configurable. A read answers only a caller that holds a per-run secret,
     and answers a string or nothing. The controller's source runs outside the closure's scope, so no name of the
     machinery shadows the source's own.
  2. A page-world run shares its heap with the page. The page can see that a run's property exists. It cannot read an
     outcome or forge one without the secret. It can still patch a builtin before a run starts, which uniterm captures
     only when the run starts. A message handler in a uniterm-owned world would hide the isolated-world case, which the
     page cannot reach already, and could not hide the page-world case, since the page-world script must hand its
     result to something the page can see. The property stays on `window` until the document goes, with its closure
     emptied. The public call exposed none of this. The residual exposure is in `docs/scripting.md`.
  3. WebKit's public call answers line 0 for every exception on this build. The private route answers 0 too, so a
     script reads the same on both. The messages already match.
  4. The adapter's call-site revision moved to 2, since the evaluate now takes a frame. The gesture driver also
     measures a call that names a subframe and a run that finishes by later gesture-off reads.
  5. The browser-script review text names the fallback condition. The kind's edition did not move, since the change
     only narrows what a script can do on a covered build and adds a requirement on an uncovered one.
- 2026-11-30: M5 best guesses (work-queue best guess). None of these reword a decision.
  1. An uncaught error is `Console.messageAdded` with source `javascript` and level `error`, which also covers an
     unhandled rejection. WebKit sends no exception event on this frontend. A `console.error` stays a message.
  2. A repeat-count update is counted as lost with reason `repeat` and never forwarded. The plan said to admit it as a
     count field. It names no message, and an event in the ring cannot change after it is stored.
  3. Only dedicated workers the page starts after the watch began are reported, found through the nested `Worker`
     events on the validated page target. Shared and service workers never reach the page target, so they report
     nothing. This narrows "Browser console covers ... workers whose exclusive scope is established" to the workers the
     adapter can prove, and does not reword it.
  4. A capability enters `PrivateIngress.relayAllowed` only in the milestone that builds the limits it keeps. M5 adds
     the console. M6 to M9 stay off for the ingress reason until their own milestones.
  5. Watching is opt in for each tab through `watch-console`, so a tab no controller asked about opens no inspector.
     A watch ends with the run, and a stopped watch restarts only by the command. A program watches at most 4 tabs and
     the fifth is refused with `busy`.
  6. Field caps are policy values with no setting: text 1,024 bytes, 8 arguments of 256 bytes, 4 frames, an address of
     2,048 bytes. Source, level, and type come from fixed lists. A report past 16 KiB arrives as its size only.
  7. A message whose source is the network is dropped, uncounted. A load's address belongs to browser network read.
  8. A value outside the adapter's schemas ends the watch, as "Protocol drift" says, and the controller sees
     `invalid-message`. An explicit `watch-console` starts again.
  9. A watch that cannot clean up, or that the user's inspector replaced, reports an event only. No pane control shows
     the state yet.
  10. The bridge sends at most 256 events in a burst and 200 a second, reports drops every 250 ms, and holds at most 64
      events and 64 KiB from a replacement target. The numbers are guesses with no measurement behind them beyond the
      smoke driver's flood.
  10a. Past the burst the bridge queues up to 64 events and 64 KiB and drops the oldest queued event when the queue is
      full, counting it as `rate`. The first draft dropped the incoming event, which kept a flood's first lines and lost
      its last. "Drops the oldest events and counts them" needs the newest kept. The queue drains every 25 ms as
      tokens return.
  10b. A worker's start and end report each take a token from the same bucket. A report past the bucket is counted as
      `worker-rate`. A worker whose start report was dropped is not tracked, so it reports nothing, which is the safe
      side. A dropped end report leaves the host's live set one worker too long, and the bridge still refuses that
      worker's lines.
  11. Losses reach the reader as stored `console-watch` events with a running total, not as gaps in the ring. The ring's
      drop accounting counts only the oldest events it evicts. A loss in the middle would break that count. A stored
      loss event can itself be evicted, and the total in the next one still holds the full count.
  12. A waiting call reads the caller's permissions when it answers, though a grant's standing permissions only grow
      within a run. The recheck is defense in depth, and a test lowers the permissions by hand. A power the user
      allowed once for the call stays in the recheck, since the dispatcher's caller closure holds it for the call. The
      event buffer keeps a kind only under a standing power, so a once-only power reads nothing retained.
  13. The timezone note in M4's As built said the protocol route was not tried "since the inspector is off for
      ingress". The route is still untried, and the inspector is no longer off. M4's text drops the reason. This entry
      does not change that decision.
  14. A watch that starts again on the same view, after an off, a run's end, or a new owner, failed with
      `connect-failed` and "the frontend reloaded". Each watch builds a new connection, and only a connection's own
      last frontend told it to wait for the fresh load. The connection now remembers each inspected view's last
      frontend across connections, and uses it only while that view shows a finished document. Pinned by the
      new-owner test, which failed before the change.
- 2026-11-30: M5 corrections of fact (work-queue best guess). No decision changed. Four statements said what the
  code did before M5 allowed the connection and the console, and each was amended in place. The text said:
  1. M3 As built: "Every inspector-backed capability stays off, for the ingress reason, which the probe holds in
     code."
  2. M3 As built, known limit: "The inspector capabilities are off today, so no script is affected."
  3. M4 As built: "The inspector capabilities stay off for the ingress reason, as in M3."
  4. M4 As built: "The per-target protocol route was not tried, since the inspector is off for ingress."
  The first two now say M5 allows the relay for the connection and the console only, and that a watched page can end its
  own watch. The third says the capabilities stayed off until M5. The fourth drops its reason, since the inspector is
  no longer off and the route is still untried.

- 2026-11-30: Amended "Response bodies" and "Isolation" for the user's ruling of 2026-11-30 on ingress (work-queue
  best guess, run amendment). The ruling counts WebKit's relay of a result through the app as unbounded ingress and
  has uniterm bound what it keeps and forwards. "Response bodies" said "Only bounded chunks cross into the app." Its
  last paragraph said the route "does not enable bulk results. It stops for a design decision before claiming M6/M8."
  Both followed M1's result, and the ruling answers them. The text now says a body crosses the relay whole, that
  uniterm refuses before it fetches anything past the limit, with an unknown size, or unfinished, and that it bounds
  what it keeps and forwards. "Isolation" said "Body size and event volume are bounded before they reach it" of the
  main thread. It now says event volume is bounded, a body past its limit is refused before it is fetched, and a body
  within the limit crosses whole, with the measured stall. No other part of either decision changed. The measured
  text limit in "Response bodies" is a separate change, recorded in guess 6 of the M6 entry below.
- 2026-11-30: M6 best guesses (work-queue best guess). None of these reword a decision. Guess 6 sets the text limit
  that "Response bodies" now states.
  1. Console and network share one hidden inspector for each tab. The session's bridge is installed once, so it
     expects the registrations of both features. A frontend that lacks the network metadata fails the console watch
     too. This follows "Protocol drift", which fails readiness on a mismatch. An `InspectorTabSession` owns the
     connection, widens its subscription as a feature joins, and closes the frontend when the last one leaves.
  2. A tab holds one inspector, and the four-tab limit counts tabs, not watches. A tab that watches both counts once.
  3. The relay allows `browser/network-read`, and `PrivateIngress.bulkAllowed` lists it as the one capability that may
     read a bulk result. A result is never read by the generic `send`. `Network.getResponseBody` is sent only by the
     body transfer, after the size check.
  4. Limits that were measured: the relay cost of an 8 MiB body, below. The text limit follows from it.
  5. Limits that are policy, with no measurement behind them: 8 MiB of anything that is not text, 32 MiB for a run, 16
     KiB chunks, 30 seconds of retention, 15 seconds for a reply or a chunk, one transfer for each tab, 32 headers of
     64-byte names and 512-byte values and 4 KiB together, 2,048 bytes for an address, 1,024 tracked requests, a 4 MiB
     parse limit for a network message in the frontend, and a burst of 512 events with 400 a second for the network
     lane. The reservation is twice the body's size while it runs. The network lane has its own bucket so a page load
     cannot starve the console, and it queues 128 events and 128 KiB, dropping the oldest.
  6. A text body is limited to 2 MiB, per the pre-approved rule that a text limit falls if control-character text
     measures far above plain text. At 8 MiB it measured 185 to 207 MB of peak footprint, against 16 to 42 MB for
     ASCII and 33 to 48 MB for binary. At 2 MiB the worst case is about 50 MB, equal to a binary body at its limit.
     A type counts as binary only when it is known to be, such as an image, audio, video, a font, a PDF, an archive,
     or `application/octet-stream`. Every other type, including one the list does not know, gets the text limit. This
     amends the "at most 8 MiB decoded" of "Response bodies" for text.
  7. The size is the bytes WebKit received for a response with no content encoding, and the larger of the received
     bytes, the summed chunk lengths, and WebKit's decoded size for an encoded one. WebKit's decoded size overstated an
     8 MiB identity body by 0, 1, and 2 MiB in three runs, and a 1 MiB gzip body by 1 MiB, so a plain trust of it
     refused valid bodies at random. A response whose headers were not seen counts as encoded. A request whose request
     event was not seen has no trusted size and is refused as `size-unknown`.
  8. The frontend updates its request table before the rate limit, so a dropped event still counts toward a size. The
     chunk sum alone could undercount when WebKit's relay loses events, which M5 saw at 87 percent in a flood.
  9. A refused body returns a synchronous command error when the host's own table decides it, such as too large,
     unknown, unfinished, a stale reference, or busy. A failure after the transfer starts fails the handle with a fixed
     name: `too-large`, `expired`, `not-finished`, `size-unknown`, `load-failed`, `bridge-ended`, `timed-out`, `busy`,
     `unsupported`, `not-watching`, or `invalid`.
  10. A reference is `<tab id>/r<n>`, bound to the controller, the view, the page, and the watch. A page is a main-frame
      commit, so a same-document move keeps the reference. A redirect keeps the reference of its request.
  11. `watch-resource-loads` stays as it was. `watch-network` is its own command and reports the full network. A load
      shows in both when both are on, as a `resource-loaded` and as the network events.
  12. A request body is reported as its byte count, never as post data. WebSockets are not reported. A request gives
      three events, a request, a response, and an end. A failure and a memory-cache load arrive as a
      `network-finished` event, with `failed` and `cached` set.
  13. WebKit does not answer a body command whose inner command id passes 2^31, and gives no error. The inner id is
      the one kept under it, and it shares that range with the ids of the generic send. The outer wrapper's id may
      pass it. The first build used larger inner ids.
  14. The transfer's host release now waits for the frontend's release before the tab may start another. A fire and
      forget release let the next transfer find the old one still held and answer `busy`.
  15. A cross-site navigation sends the new document's request and response before the page target commits. The
      frontend drops events from a target it has not validated, so the new document's end arrives with no request.
      Later loads on the new target report, though a few seconds late in one run. This is how M5's console behaves too.
  16. `browser-network-read` moved to edition 1 for its headers and bodies, as M4's best guess 1 planned. The sheet
      and policy text name cookies, authorization, bodies, their limits, and the Inspect Element menu change.
  17. `BrowserInspector` sources and the shipped compatibility record changed, so the adapter digest and the record
      were rewritten. `PrivateIngress.bulkResultsBounded` is gone, and `InspectorConnection.bulkResultsAvailable` takes
      a capability.
  Measurements, in one place. The platform is macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3, arm64, in a debug build.
  Each is `Network.getResponseBody` of an 8 MiB response through a connection with every method admitted, and the cost
  is the app process's peak footprint growth, the call's duration, and the longest gap of a main-actor heartbeat. The
  ranges are across runs of one probe and the smoke driver.
  - ASCII text: 8,388,668 bytes relayed, +16 to +42 MB, 19 to 52 ms, a stall of 11 to 21 ms
  - Binary, base64: 11,184,871 bytes, +33 to +48 MB, 25 to 71 ms, a stall of 9 to 26 ms
  - Control characters, 0x01: 50,331,708 bytes, six times the body, +185 to +207 MB, 174 to 326 ms, a stall of 43 to 74 ms
  - Quote characters: 16,777,276 bytes, twice the body, +50 MB, 184 ms, a stall of 41 ms (one run)
  - A refused body of 8 MiB plus one byte: the app grew by 0 KB, with no command sent
  M1's As built result sentence "Bulk results stay off, and M6 and M8 wait for a design decision" is a record of that
  day and is left as written.
- 2026-11-30: Amended five more places for the user's ruling of 2026-11-30 that WebKit's relay counts as unbounded
  ingress (work-queue best guess, run amendment). The ruling answers each, so no override is pending. The ADR-07
  exception's own scope is unchanged. Each text said:
  1. "Native private-call failures": "This exception does not permit unbounded page data to traverse the app or relax
     the M1 ingress proof." It now says the exception does not widen what traverses the app, that WebKit's relay is
     accepted under the ruling, and that uniterm bounds what it asks for, keeps, and forwards.
  2. The Risks entry "Unbounded protocol materialization crosses the host": "Mitigation: M1 measures oversized
     messages before any bulk capability is enabled; a failing route stops for a design decision." M1 did measure, and
     the ruling answered the stop. The mitigation now names the ruling and the per-capability limits.
  3. M1's check "Oversized protocol bodies are measured at the host boundary; full results never enter host callbacks
     before slicing". The check is annotated, since the ruling accepts the relay. M1's As built stays as a record.
  4. "Isolation": "the bridge adds no helper process, and keeps page data out of uniterm's process except as bounded
     messages". It now names the actual bound, the size limits on what it asks for, keeps, and forwards. The bullet
     "No bridge call blocks the main thread, per ADR-08" is not reworded. A sentence after it now says the measured
     74 ms stall is WebKit's own relay work, which the limits bound and ADR-08 allows.
  5. "Response bodies" Rationale: "The fixed limits are explicit product bounds, not measured WebKit thresholds." The 2
     MiB text limit is now measured, so it says so, and the other limits stay policy.
  "Fallback order" is left as written.
- 2026-11-30: M6 review round (work-queue best guess). Findings of the review changed these, none of which reword a
  decision.
  1. A mislabeled script served as `image/png` would have taken the 8 MiB limit. Measured on this WebKit with 4 KiB of
     0x01: a script returns as text whatever its type, a stylesheet with a wrong type is not held at all, a fetch or
     an XHR is base64 for `image/png` and text for `text/plain`, and an image returns an empty text body. The binary
     limit now needs both a binary content type and a Fetch or XHR request. Every other type gets the 2 MiB text limit.
     An image body is read as empty text, which is WebKit's answer, and is limited to 2 MiB.
  2. A size of zero is never known, and a size from the memory cache's `bodySize` or from a response whose source is
     not the network is never known. A disk-cache hit could report no bytes received. Neither cache could be provoked in
     the harness. A second load of a cacheable image went to the network, so those two reports have no measurement and
     stay unknown. A body of nothing is therefore refused as `size-unknown`.
  3. Every event of one request carries the reference its first event got, so a request that straddles a commit
     correlates. A new request that reuses a request id, which WebKit does across documents, gets a new reference. The
     reference keeps the page it began on, so a body of the document a commit replaced is refused as stale.
  4. A watch handle detaches only its own listener. A stale handle's stop no longer strips a newer watch of the same
     feature.
  5. The session clears its closing task once awaited. The console ready timeouts reproduced in 3 of 5 runs of the whole
     `BrowserAppletTests` module, and in none of the runs of `BrowserConsoleTests` alone. The failing test is
     `testStoppingAndStartingAgainEndsWithTheDeveloperExtrasRestored`, which uses no network watch, so the shared chain
     and a body wait are not the cause. Timed attach and detach calls stayed at 0.2 s and 0.1 s. In the failing run the
     second watch's frontend gained a visible window, the session read it as the user's inspector and ended the watch
     with `user-inspector`, and the close that followed saw the window and left the page's developer extras on. That
     window comes from WebKit handing back the reused frontend. It is the mechanism M5's best guess 14 works around.
     The cause is traced in guess 6.
  6. A connect waits 250 ms after the same view's inspector was closed. Reusing the frontend of a view whose inspector
     was just closed made WebKit show it in a real window after its reload finished. A stress test of 12 stop and
     start rounds failed at round 3, 4, 10 or 11 in each of 5 runs without the wait. It passed in 4 of 4 runs with it,
     and the whole `BrowserAppletTests` module passed in 5 of 5 runs. A fresh frontend never showed a window. A pause of
     60 ms did not help, and neither did hiding the inspector after the close, overriding the frontend's own bring
     to front call, or restoring the developer extras before the close. The window flips `isVisible` without a
     `window` change, so no signal marks it. The host cannot tell it from the user's own inspector, so the wait keeps
     the frontend from ever being reused while WebKit still closes it. The wait is a measured pause, not a signal, and
     is the cost of reconnecting after a stop. If a wait of 250 ms proves too short, a confirmed-close signal would
     replace it.
- 2026-11-30: M7 best guesses (work-queue best guess). None of these reword a decision. The user ruled on guesses 1
  and 12 in the entries below, and guess 4 is superseded in part.
  1. Throttling is unavailable on this build. This WebKit's inspector protocol has no
     `Network.setEmulatedConditions` or any command like it. The smoke driver reads the registry and records
     `browser/network-throttle` as a fail. The command `set-network-throttle` follows the timezone precedent of M4. It
     stays in the schema and refuses as unsupported, naming the capability. The user ruled on it. See the entry
     below. Amended 2026-11-30.
  2. A held request reports its address, its method and the size of its post data, or its status, status text, and type.
     It reports no header and no body, so network control alone never shows what network read shows. A header edit is
     merged in the frontend onto the held request's own headers, since `interceptWithRequest` replaces the whole set. An
     edit that names a header can therefore be blind. A held request whose headers pass 32 KiB refuses a header edit.
  3. A rule is exact address equality, or a JavaScript regular expression matched anywhere in the address, and the rule
     is case sensitive unless the call says not to. The bridge's own matcher decides which interceptions it takes.
     WebKit's matcher was not compared, so a request WebKit holds for a rule the bridge does not match is continued by
     the frontend. That fails open.
  4. The hidden frontend holds none of the user's Local Overrides, so no rule is refused for repeating one. Superseded
     in part; see the entry below. Amended 2026-11-30.
  5. Limits that are policy, with no measurement behind them: 32 rules, 2,048-byte patterns, 64 held requests, a burst
     of 128 reports and 100 a second, a 16 KiB mock body, 16 KiB of post data, 16 header edits, the frontend's fallback
     of 40 seconds, and a 2.5 second wait for a reset. The 30-second deadline is the proposal's. A request past the held
     limit or the rate continues at once, counts as `intercept-overflow` or `intercept-rate`, and is never queued.
  6. The control commands are never admitted through `send`. The bridge builds each WebKit command from its own
     operation and checks the operation's arguments, and the host checks them first. The session's registration check
     expects the eight commands and two events, so a frontend without them fails readiness for every watch on the tab.
  7. Control holds the same hidden inspector as the console and network watches and counts once against the four-tab
     limit. The relay allows `browser/network-control`. It never lists throttling.
  8. A mock sends its body as base64.
  9. A replaced view ends control with the reason `view-replaced`, since a held request and a rule belong to the view's
     page target. A page target swap inside one view keeps the rules and puts them on the new target.
  10. The cache setting a reset restores is the frontend's own, read from the frontend's setting, and never `false`.
      Reset never writes it.
  11. Measured on macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3, arm64, in a debug build. Interception works with no
      `setInterceptionEnabled` from the bridge. A request intercept carries `requestId` and `request` with `url`,
      `method`, `headers`, and `postData`. A response intercept carries `requestId` and `response` with `url`,
      `status`, `statusText`, `headers`, `mimeType`, and `source`. Both stages of one request share a `requestId`. All
      the commands are registered for the page target, `setResourceCachingDisabled` among them, though its target
      types list no page. A held request is invisible to the server until it continues, which the tests read from the
      server's request log. A removed `Accept` header is put back by WebKit, and a removed custom header stays removed.
      A dedicated worker's own fetch was not held. A same-site main document request was held by a rule, and a
      cross-site one was not. Closing the frontend with a request held released it, with one hit at the server. `fetch`
      on a non-persistent store is never cached, so the cache tests load scripts. WebKit returns the page to caching
      when the frontend closes, so a cache setting lives only while the frontend is connected. After a controller turns
      the cache on, a script the page had already loaded is answered from the page's memory with no new hit.
  12. The user's own inspector state reaches the hidden frontend. A `localStorage` value written by a visible Web
      Inspector window on one view was read by a hidden frontend on another view, which had a different inspected data
      store. The key is `com.apple.WebInspector.disable-resource-caching`. The hidden frontend applied it to its page
      at connect, so a user's Disable Caches choice already applies to a controller's tab while a console, network, or
      control session runs. A fresh process already held 15 keys, so the store outlives a launch. The frontend's
      IndexedDB `com.apple.WebInspector` holds a `local-resource-overrides` store, and the hidden frontend reads
      `WI.networkManager.localResourceOverrides`, so the user's Local Overrides belong to the same store. That one was
      read but not exercised against a controller's request. The hidden frontend can write as well. The user ruled
      for separate storage, which is built. See the entry below. Amended 2026-11-30.
  13. `BrowserServices.interceptTiming` carries the clock and the deadline, so a test fires the 30 seconds by moving its
      clock. The deadline has no setting.
  14. `BrowserTestSupport` gained a `ManualClock`, and the smoke driver for control runs after the network driver. The
      adapter digest and the shipped compatibility record were rewritten.
- 2026-11-30: Throttling is unavailable on this build. The user chose "Unavailable here" over dropping throttling from
  the proposal or building another route. Throttling is offered only on a WebKit whose protocol has
  `Network.setEmulatedConditions`, and the capability stays and always reports unavailable here. A new settled
  decision, "Throttling", carries the revisit hook for a later macOS release. Amended three places. The texts said:
  1. "Permissions": "Browser network control covers interception, mocking, throttling, and cache control."
  2. M7's check: "Throttling and cache control apply to the controller tab only".
  3. M7's check: "Stop, revocation, tab/view replacement, and bridge loss release pending interceptions and remove rules,
     throttling, and cache overrides without replaying a request".
  **Decided by:** user
- 2026-11-30: The hidden frontend gets storage of its own. The user chose "Separate storage" over leaving the leak
  documented. The user's Web Inspector state never reaches a controller tab, and the controller never touches it. A new
  settled decision, "The hidden frontend's storage", records the direction. The measurements:
  - Before: a visible inspector window wrote `com.apple.WebInspector.disable-resource-caching` to `localStorage`, and a
    fresh hidden frontend on another view read `true` and applied it to its page. The frontend view's website data store
    is the default persistent one. `_WKInspector` has no configuration or data store hook. Its methods are attach,
    close, connect, detach, hide, show, and the like. `_WKInspectorConfiguration` exists, and it applies only to
    `WKInspectorViewController`, which WebKit's own docked inspector builds from a page reference.
  - After: the same fresh frontend read `false`, no stored key, `indexedDB` undefined, and the marker true. A test pins
    each, and it fails when the replacement is removed, because the connection then refuses to connect.
  - A plain `debugger` statement under a watch, with defaults and no stored state, paused the page, made the
    frontend's window visible, and moved the connection to handed-off. Separate storage does not change that, since
    pausing on a debugger statement is the frontend's own default. The bridge now deactivates breakpoints with
    `Debugger.setBreakpointsActive(false)`, which stopped the pause in a probe where `setPauseOnDebuggerStatements(false)`
    also did. A reset restores `WI.debuggerManager.breakpointsEnabled`.
  The mechanism is a best guess: a user script at document start, added to the frontend's content controller, replaces
  `localStorage` with a Proxy over a Map and `indexedDB` with undefined. The frontend connects and works with no
  IndexedDB. The connection checks a marker, reloads the frontend once when the script missed its first document, and
  throws when the marker is still absent, so a frontend never runs on the shared store. It depends on the frontend
  tolerating a missing IndexedDB, and on `_WKInspector` still handing back a view whose content controller takes a user
  script. Nothing writes the shared stores. Guess 4 of the M7 entry (a rule that repeats a user override is refused as
  `conflict`) is removed, and guess 12 is answered by this decision. The frontend's own state is lost with each
  connection, so Disable Caches, breakpoints, and overrides never carry over between sessions.
  **Decided by:** user
- 2026-11-30: M7 review round (work-queue best guess). None of these reword a decision.
  1. Finished interceptions were forgotten only when a script answered one. The deadline path, an expired report, and a
     lost target never pruned, so the table grew with every request. All of them prune now, to 256 finished entries. A
     test with the limit at 2 failed before.
  2. A regular expression ran on any address, however long. An address over 2,048 characters is not matched and fails
     open. Measured: a backtracking rule `(a+)+$` on an address of 27 `a` characters and a bang stalled the frontend's
     thread for 1.1 s, which also runs the answers and the fallback timer, and stalled the page's own main thread for
     2.7 s. The second is WebKit matching an `isRegex` rule in the page's process. The cap does not bound either, since a
     short address can still backtrack. The docs say so.
  3. A removal WebKit refuses was dropped from the frontend's table before WebKit answered, and went unseen. The rule
     stays, no longer matches, is reported as `rule-failed` with `refused`, and a reset removes it again. A test that
     removes the interception behind the bridge failed before.
  4. The frontend checks the mock's headers, the header edits, and the base64 body again, as the host does. An answer the
     frontend refuses now continues the request, so a request never waits on a timer the host gave up. Caps are tested
     on both sides.
  5. A `cache-ready` event reports that WebKit holds the cache setting, so a script and a test wait for it instead of a
     pause.
  6. `controlUsed` starts true, so every retirement resets, since the debugger guard is control state. The reset waits on
     a continuation and a timer on the main actor and blocks nothing.
  7. The scripting guide and the `set-cache-disabled` summary no longer claim that Local Overrides apply to a controller's
     tab. Only Disable Caches was ever measured, and neither applies now.
  8. Sleeps that remain in the applet tests are negative proofs against a real server, and each says so. The cache pauses
     are replaced by `cache-ready`.
- 2026-11-30: M8 amended text (work-queue best guess). No decision with a `Decided by` line of user changed. The texts
  said:
  1. "Permissions": "Browser debug covers the debugger, profilers, heap, and CSS matched rules." A heap snapshot is
     refused as unsupported, so the sentence now says profiles and names the refusal. See guess 1 below.
  2. "Response bodies": "Profiles, heap snapshots, and oversized raw command results use the same bounded result path
     and per-run budget. Their retained representation is capped at 8 MiB per result." Heap snapshots left the list, a
     profile gained its 10-second end, and the sentence says a snapshot is never asked for.
  3. M8's check: "A profile and a heap snapshot return within their size limits". It could not be met as written, since
     a snapshot has no size bound before it is sent. It now reads: a profile returns within its limit, and a heap
     snapshot is refused as unsupported.
  4. M8's check: "Debugger effects cannot pause another tab or shared worker; user-gesture evaluation actions require
     browser input". The probe showed that a pause stops the pop-up of the paused page. The check now adds that a tab
     with a pop-up, or that is one, is refused.
- 2026-11-30: M8 best guesses (work-queue best guess). None of these reword a decision. The user rules on guesses 1 and 9
  at the end of the run, and the user asked to see each limit decided in the milestone that builds it, so every number
  below is marked as measured or as policy.
  1. A heap snapshot is not built. The capability `browser/heap-snapshot` stays in the set of names and always reports
     unavailable. `take-heap-snapshot` refuses as unsupported and names it, and no code sends `Heap.snapshot`. The
     command has no size parameter, so nothing bounds the result before WebKit sends it, and WebKit relays the whole
     message through the app first. Measured: a snapshot of a one-line fixture page was 185,260 bytes. The smoke driver
     records `browser/heap-snapshot` as a fail with that reason. Alternatives: limit after the relay, which cannot bound
     the stall, or estimate from the memory domain, which can undercount and breaks "a size may run over and never
     under".
  2. Debugging is explicit. It starts only with `watch-debugger`, and a set of
     breakpoints before its ready event is refused with `not-debugging`. Policy.
  3. Resume in the pane resumes the page and turns controller debugging off for the session. The console and network
     features stay. Stop ends every inspector feature of the tab with `user-stopped`. Policy. The user should confirm
     that Stop reaches the console and the network.
  4. The 30-second deadline runs from the first pause of an episode. A step does not restart it, and a pause after the
     controller's own resume starts a new episode. The deadline is the proposal's value.
  5. A pause the controller did not cause is resumed by the frontend at once, counted, and never shown to the
     controller. The user's stored breakpoints are untouched, since the hidden frontend holds none.
  6. A breakpoint has no condition and no action. A condition runs page code, which this permission does not grant by
     itself, and an action's gesture flag would be a second gesture path. Raw passthrough can carry either.
  7. A breakpoint names its script by address or by regular expression and a line. One by script ID is not offered,
     since script-parsed events never reach the host. Raw passthrough can set one.
  8. Limits that are policy, with no measurement behind them: 32 breakpoints, patterns of 2,048 bytes, 16 frames, a
     function name of 256 bytes, an address of 2,048 bytes, an expression of 16 KiB, a returned string of 4,096
     characters, a parse limit of 4 MiB for a pause or a reply in the frontend, a profile length of 5 seconds, which a review lowered from 10, a
     profile parse limit of 32 Mi characters, the frontend's fallback of 40 seconds, and a wait of 2.5 seconds for a
     recovery. The matched rules are cut to 32 rules and 24 properties each, with a selector and a value of 1 KiB, and
     40 KiB in all. The rules and property counts came out lower than first planned, since the host's validation
     allows 4,096 nodes in one value, and 64 rules of 32 properties are 8,500.
  9. A profile is capped at 8 MiB kept and forwarded, and ends at 5 seconds, lowered from 10 by the review round. The frontend checks the length of WebKit's
     message before it parses it. The cap applies after WebKit's relay, which carries the whole message through the app
     whatever the cap. Measured on a debug build: a page that spins for 40 ms of every 50 gave a profile of 28,347 bytes
     over 1.5 seconds, with the app's peak footprint growing 3 MB and the main actor stalled for 8 ms. A page that
     recurses 8,000 deep in the same loop gave 386,165 bytes, growth of 59 MB, a stall of 48 ms, and 2.7 seconds. A
     profile that reaches the 8 MiB cap was not measured. A later run of the recursive page in the smoke driver sent a
     profile message of 45,156,551 characters through WebKit's relay, past the frontend's parse limit of 32 Mi
     characters, and the frontend refused it with `too-large` and its size. So the relay cost has no ceiling that this
     cap sets, and the runs of one page ranged from 386 KB to a message of 45 MB. A test lowers the parse limit and
     proves the refusal.
  10. A paused tab does not count as hung, and a page load the user starts on a paused tab resumes it first.
  11. A pause freezes the pop-up of the paused page and no other page. Measured with a page that opens a pop-up: the
      opener's pause stopped the pop-up's timer in every run. Views of the same process pool and of another pool read
      as running in some runs and as still in others, so unrelated views are not shown to be isolated. So
      `watch-debugger` refuses a tab that has a pop-up or is one, with `shared-page-group`, and a pop-up that opens during
      debugging ends it as a recovery does. A shared worker of the same site was measured in the review round and a
      service worker was not. See the entry of the review round.
  12. Measured: `emulateUserGesture` false gave `navigator.userActivation.isActive` false in a paused frame, and true
      gave true. The default is no activation.
  13. Measured: a pause reports the reason `Breakpoint` for a breakpoint, and the pause event reaches the frontend with
      its frames. A page that pauses itself every 50 ms with `debugger` was resumed each time, and the frontend's window
      stayed hidden. Its counter advanced slowly, since each tick costs a round trip through the frontend, so a test
      that reads the page waits for a few seconds and not half of one.
  14. Not measured: the frontend's default exception breakpoints. The bridge reads `allExceptionsBreakpoint` and
      `uncaughtExceptionsBreakpoint` from the frontend and falls back to `none`. A recovery gives that back only when the
      controller changed the setting.
  15. A reset has a scope, `network`, `debug`, or `all`. Before this, one reset put back everything, so ending the
      debugger would have removed a network rule on the same inspector. A connection's retirement uses `all`.
  16. `BrowserServices.debugTiming` carries the clock and the deadline, as `interceptTiming` does. A test fires the 30
      seconds by moving its clock, and the timer registers its sleep on the turn after a pause arrives, so a test waits
      a short moment before it moves the clock.
  17. A bug in the first build: the frontend's report of a recovery used a field named `kind`, which the envelope's own
      `kind` overwrote, so the host never read it and ended the session with `cleanup-failed`. The field is now `what`.
      A race in the same path is fixed too, where the report arrived before the host began to wait for it. The tests that
      resume at the deadline and by the pane failed before both fixes.
  18. The adapter digest and the shipped compatibility record were rewritten. Existing documents that disagree with the
      code: the scripting guide's sentence that the bridge keeps breakpoints inactive for as long as it runs now says a
      debugging controller lifts that.
- 2026-12-01: M8 review round (work-queue best guess). None of these reword a decision. The user rules on guess 3 at the
  end of the run.
  1. Queued calls never settled. A matched-rules call or a profile waits for the debugger to start. When that wait ended
     without the debugger, the handle stayed pending and the profile's slot stayed held. Each queued call now carries a
     drop that fails its handle with the stop reason. A test failed before.
  2. A step sends no resumed event. Measured: a step over the last statement pauses at the closing brace with the reason
     `other`. A step that leaves the outermost frame pauses at the next statement the page runs, and nothing follows
     when the page runs none. The old code kept `stepping` and `expect` set, so a later `debugger` statement was taken
     for the controller's, and the host timer recovered the page 30 seconds after the original pause. The frontend now
     counts a step settled when no pause comes in 2 seconds (policy), clears both, and reports the page as running with
     `settled`. The host ends the episode on that report. A pause that arrives while a step is pending replaces the
     current one in the same episode. A test failed before.
  3. The profile duration cap is 5 seconds, lowered from 10, a best guess for the ruling. No option bounds a profile's
     depth or its samples. Measured: the recursive page gave a message of 39,034,108 characters for 1.5 seconds, a 130
     MB peak in the app, and a 67 ms stall of the main actor, and delivered nothing in 23 seconds at the cap. The relay
     is not bounded. The new "ADR Deviations" section records ADR-08 and ADR-07 against it, citing the ruling of
     2026-11-30.
  4. Worker pauses. Every pause of a dedicated worker resumes, including one past the worker cap or of an untracked
     worker. The reply to a worker's resume, and to the resume of a pause on a target the bridge has not validated, is
     routed back and settles its callback. Before, each pause left one callback. A test with a worker that pauses every
     20 ms failed before.
  5. Shared worker, measured with two pages of one site on one store and pool: a pause of the first page did not stall
     the worker, and a breakpoint at the worker's own script did not pause it. A service worker was not measured.
  6. The user's own navigation, by address, Reload, Back, or Forward, resumes a paused page first and clears the stopped
     card. A test failed before.
  7. Found, not fixed. A page that pauses itself with `debugger` from its first moment can beat the bridge during the
     connect. The frontend shows its window for a pause that arrives before the bridge hooks in, which ends the connect
     as a user inspector. The driver connected five times and this run lost none, and an earlier run lost one. The fix
     is to hook earlier or to stop the frontend's window from showing, and either needs a design call. It predates M8.
  8. Test touchpoints added after the pattern of the network control milestone: a `debug` schema in the powered fixture,
     the permission tables of the dispatcher and the window tests, the Janet helpers, and `await-debug-result` failing
     with `hidden-kind`.
  9. Found and fixed. A running app read no compatibility record, so every private capability was off in the app while
     the package tests passed. Xcode builds a package's resource bundle in the macOS layout, with its files under
     `Contents/Resources`, and the reader looked only for a flat bundle, which a test host has. The probe's reason in
     the app was "no compatibility record". The three new UI tests failed on a missing `import uniterm/browser` in
     their script, and then skipped because the app reported no private capability. The reader now looks in both
     places, and a test with a bundle in the macOS layout failed before. The bug dates from the module's first
     milestone, and it left every UI test that depends on a private capability skipped. The digest and the record were
     rewritten.
- 2026-12-01: M9 best guesses (work-queue best guess). No decision with a `Decided by` line of user changed. The user
  rules on guesses 1 and 2 at the end of the run, and each number below is marked as measured or as policy.
  1. Raw does not imply UTERM-019's powers. Cookies, reload, snapshots, and a page load are refused, and a user gesture
     needs `browser-input`. The review round corrected the review text: it no longer says raw includes the other
     inspector powers, since raw cannot pause, intercept, or set breakpoints. See the review round below. Alternative:
     raw grants what UTERM-019 grants too, which the review text would then name. The user should rule.
  2. DOM and style-sheet edits, and `Runtime.evaluate`, `callFunctionOn`, and `awaitPromise`, count as page state and
     not as inspector state. They are admitted, and the tab counts as scripted, so run end rebuilds it. A rebuild ends
     what they added to the document and the heap. The review round found that page code also reaches effects the
     table refuses elsewhere, and so these now need `browser-script` as well. See the review round below.
     Alternative: refuse them as `no-reset` until a reset exists for each. The user should confirm.
  3. No raw breakpoint is admitted. The typed commands own the effect and have the host's timer, so a raw breakpoint
     would need its own record and recovery. `Debugger.setBreakpoint`, `setBreakpointByUrl`, `removeBreakpoint`, and
     `evaluateOnCallFrame` are refused as `typed-route`. The plan listed raw breakpoints as tracked and admitted while
     debugging. This is narrower than the plan.
  4. `send-raw` answers with a handle at once and the reply is read under the handle. The plan had it wait. The
     dispatcher lets only a command with no effect wait, and a raw command may change the page. A record of kind
     `result` in the raw ring says a handle is ready, so a completion never takes room in the typed ring.
  5. Drift fails raw readiness only. The bridge reports the live signature of each admitted command, and the host
     compares it with the table's. A mismatch names the commands, the raw attach fails with `raw-drift`, and every other
     feature of the session goes on. A command the table does not name needs no check, since it is refused.
  6. A raw result shares the one body slot with typed bodies and profiles. A typed read preempts a raw result that
     waits, and the raw call fails as `preempted`. A raw result that finds the slot taken fails as `busy`.
  7. The oversized bound applies after WebKit's relay. The frontend parses a raw reply up to 32 Mi characters (policy),
     re-serializes it, and refuses one past 8 MiB (policy, as for bodies and profiles) with its size. It answers one
     up to 16 KiB inline, and anything larger goes through the body transfer in 16 KiB chunks. A reply past the parse
     limit is refused by its length alone. The relay is not bounded. A method with no bound before WebKit sends is
     refused, as `unbounded-bulk` or `typed-route`. This rests on the guesses of M8 that the user rules on.
  8. Raw lane: burst 128, 64 a second, a queue of 64 events or 128 KiB that drops its oldest. At most 4 calls in flight,
     32 subscriptions, parameters up to 24 KiB, 100 results a page of `IndexedDB.requestData`. All policy. The ring is
     the proposal's: 1,024 records or 1 MiB, 16 KiB a record, 8 MiB a run. A reply carries at most 48 KiB of records
     (policy), under the script reply's 63 KiB payload.
  9. A worker call is admitted for the `Runtime` commands that need no context id, and only for a live dedicated
     worker the bridge tracks. A worker's objects are checked for the format and not for a context, since a worker has
     one global. A shared or service worker is never addressed. Measured: a worker evaluation answered through the
     wrapper. Not measured: a worker's object id format apart from its shape.
  10. The context rule rests on the measured context types and object id format. Measured on this build: a page's
      frame has a context of type `normal`, and a named content world has one of type `user` whose name is the world's.
      The object id reads `{"injectedScriptId":1,"id":1}`, and the id is the context's own. A cross-origin frame has
      its own `frame` target and a context in the list, so a context counts only in a frame whose origin is the main
      frame's. A frame the frontend cannot place fails closed. The call frame id was not measured, and no call frame id
      is accepted.
  11. `DOM.getDocument` is answered from the document the frontend holds. Measured: a second WebKit answer bound a new
      root (21, then 25) and a node id of the first failed in the same call chain, while the frontend's own document
      was node 1. The raw answer carries the root's id, type, name, and child count, and the children come from
      `DOM.requestChildNodes`. A test shows a second call answers the same root, a node of the first still answers, and
      the typed matched-rules read still works after the raw traffic.
  12. DOM storage and cookie writes, `clearObjectStore`, and the logging level are refused as `shared-scope`. Storage
      reads need the main frame's origin. Measured: an origin of no frame of the page was refused by WebKit itself.
  13. The three commands that take a script id are `unmeasured` and refused. The frontend's own record marked a
      content-world script `injected` in one run and not in another, so the check could not be trusted. Reading a
      script by its id stays with the typed commands, which has none yet.
  14. Measured relay of a raw `Runtime.evaluate` on a debug build, in the smoke driver: 4,194,304 characters of ASCII
      gave 4,194,361 bytes kept, +8 MB peak in the app, 104 ms, and the main actor stalled 7 ms. 2,097,152 control
      characters escape to six bytes each and were refused as `too-large`, with +27 MB, 60 ms, and a 15 ms stall. A
      result of 8,388,609 characters was refused with +16 MB, 34 ms, and a 7 ms stall. An earlier probe measured +20 MB
      and 30 ms for 4 MiB. The relay of a result larger than that was not measured, so its cost has no ceiling here.
  15. Frame targets exist. The frontend lists a target of type `frame` for each iframe and one of type `page`. A raw
      command goes to the page target only, so a frame target is not addressed, and a context of another origin's frame
      is refused.
  16. The registry of the shipped frontend has 239 commands, 110 events, and 25 domains for the page target, and two
      more commands, `DOM.getDataBindingsForNode` and `DOM.getAssociatedDataForNode`, for `itml` only. The plan counted
      241.
  17. A raw event past 16 KiB is counted as `oversized` and not stored, so a console message of 9,000 characters with
      its parameter copy counts as one. A drop count in a read is cumulative since the session began, and a reader
      compares it with the last one. The typed buffer's count is since the cursor.
  18. A frame the frontend does not place and a worker reply past the frontend's 128 KiB frame limit are dropped, so the
      worker call times out. This was not tested.
  19. No UI test covers the review sheet's text for raw, since it appears in the package test of the review text and no
      UI test reads a permission's text. Best guess.
- 2026-12-01: M9 amended text (work-queue best guess). No decision with a `Decided by` line of user changed.
  1. M9's first check read "An admitted raw command sends one scoped protocol message and returns its reply". It now
     says the reply comes under a result handle. See guess 4 above.
  2. "Raw events" says a raw read "has its own cursor and dropped count". The count is cumulative for the session, and
     the reply carries the ring's generation. See guess 17.
  3. The existing documents that disagreed with the code: `docs/scripting.md` gains the four commands, the raw limits,
     and the table's classes. The adapter digest and the shipped compatibility record were rewritten.

- 2026-12-01: M9 review round (work-queue best guess). No decision with a `Decided by` line of user changed. The user
  rules on guess 1 here, which is a consequence of M9 guess 2 above.
  1. Raw commands that run page code or edit the page also need `browser-script`, as a gesture needs `browser-input`.
     This covers `Runtime.evaluate`, `callFunctionOn`, `awaitPromise`, `getCollectionEntries`, the `resolve*` commands
     that make objects, the DOM edits, and the style sheet edits. Page code can write the origin's storage and
     cookies, send requests, and navigate, which the table refuses as `DOMStorage.setDOMStorageItem`, `Page.setCookie`,
     `Network.loadResource`, and `Page.reload`, and ADR-14 says one power never silently grants another. The host and
     the frontend each refuse a call without it as permission-missing, naming browser script. The `resolve*` commands
     only make an object, and need it too, which is conservative. A test shows a call without it refused and a call with
     it run. The review text, the policy text, and `docs/scripting.md` now say what raw reads, that page code needs
     browser script, what page code can do and that it stays after the run, and that raw never pauses, intercepts, sets
     breakpoints, or captures. They no longer say raw includes the other inspector powers or that every effect can be
     taken back. They say plainly that raw's events include console messages and network events with headers.
     Alternative: raw page code needs no second power, which gives a controller with only raw what `browser-script`
     gives. The user should rule.
  2. An object id inside `arguments` is checked like a top-level one. Measured with a connection that admits every
     method: WebKit refused a content-world object passed as an argument of a page object's `callFunctionOn`, so it
     would have refused anyway, and the check is the host's own. A call with a forged argument is refused as
     `object-refused`, and one with an id the session was not handed as `not-issued`.
  3. Object ids and style sheet ids are admitted only if a raw reply or event handed them out. Measured: an object the
     frontend holds in the page world had the id `{"injectedScriptId":1,"id":2}`, and WebKit answered a read of it, so a
     guessed id reached the frontend's own objects. The bridge scans each reply and each raw event for `objectId`,
     `promiseObjectId`, and `functionId`, and each reply for `styleSheetId`, and keeps at most 8,192 per scope (the
     page, each worker, and the style sheets). The set empties when raw ends and when the target changes, so an id
     from before a reset is `not-issued`. A page that prints text shaped like an id cannot add one, since the text is
     escaped in the reply. Policy.
  4. `Canvas.requestContent` and `LayerTree.requestContent` are refused as `navigation-or-capture`, since they return
     image data of a page's size with no bound before the send, as the snapshot commands do.
  5. A `frameId` must be a frame of the main origin. Best guess: the replies of `Page.getResourceTree` and
     `CSS.getAllStyleSheets` are filtered in the frontend and not refused, since a controller still needs the main
     origin's own tree and sheets. A frame of another origin is cut with its subtree, and a header whose frame is of
     another origin is cut. Refusing the commands would be simpler, and would take a read away that is safe. A test
     shows the tree without the cross-origin frame, and that the frame is refused by id. The filter fails closed: a
     tree whose root is of another origin is refused.
  6. Stop in the pane ends raw with the reason `user-stopped`, as it ends the other features. It did not.
  7. The proposal text that disagreed was amended in place: "What scripts see", "Permissions", and "Raw events". The
     As built block says raw calls are at most 4 of the host's 256 pending. "ADR Deviations" gained an entry that
     covers the relay of a raw result, with the measured figures. M9's check names `read-result`, and the Janet helper
     `await-raw-result` waits on the result record and reads with it.
  8. Two gaps of the first report are closed: the host drops a waiting raw transfer when a typed read starts, and the
     frontend drops it when a profile starts, and the user's inspector ending raw with calls waiting is tested against a
     real inspector. A typed body read in the frontend shares the code of the profile case and has no run of its own.

- 2026-12-01: Final review (work-queue best guess). No decision with a `Decided by` line of user changed. The user
  rules on guess 2 at the end of the run.
  1. A bug. `evaluate-on-frame` never marked its tab as scripted, so a debugging controller's evaluated code kept
     running in the user's page after the run, since the run's end rebuilds only scripted tabs. The command now marks
     the tab before the evaluation starts. A test shows the tab rebuilt at the run's end. The review text now says the
     effects of evaluated code are cut when the run ends, and that a gesture needs browser input.
  2. Best guess: `evaluate-on-frame` also needs `browser-script`, as a raw command that runs page code does. It runs
     page code as the user, and ADR-14 says one power never silently grants another. A call without it is refused as
     `permission-missing` and names browser-script. The text said, in "Permissions": "Browser debug covers the
     debugger, profiles, and CSS matched rules." It now adds that evaluation in a paused frame needs browser script as
     well. The review text, the policy text, the command's summary, and `docs/scripting.md` say the same. Alternative:
     browser debug alone covers evaluation. That gives a controller that holds only browser debug what browser script
     gives. The user should rule.
  3. A bug. The hidden frontend's replacement of `localStorage` and IndexedDB stayed on the frontend view after the
     session ended. WebKit shows the same view to the user's own inspector, so an inspector opened after a watch ran
     on in-memory stores, with no IndexedDB, and lost the user's settings, breakpoints, and overrides. It is measured
     in the real WebKit in three orders: the user opens the inspector after a watch ended, after a watch closed, and
     while a watch is live. A session's end now takes the script off the view. A frontend that still runs on the
     replacement is closed when it is hidden, so WebKit loads a fresh one, and it is closed and shown again when the
     user's inspector is visible. A reload of the visible frontend did not reconnect it, since it counted no console warning in 20 seconds, so it is not used.
     The text of "The hidden frontend's storage" is unchanged. This keeps its rule that no route may fall back to the
     shared store, and adds that the replacement never outlives the bridge's use of the view.
  4. A bug the same change fixed. A watch could not start on a tab where the user's inspector had been open. The first
     connect reloaded the frontend the user had left, the reload never answered, and the connect failed. A connect now
     closes and reopens the inspector when the document it finds lacks the replacement, so WebKit loads one that has
     the script. A connect also waits for the previous session's cleanup before it waits out the close, since that
     cleanup can close the inspector.
  5. A cap. Control command ids ran from `idBase + 120,000,000` upward with no end, so after 10 million commands they
     would have met the raw ids at `+130,000,000`. A page that loops `debugger;` under a debugging controller grows
     the count. The ids now cycle inside that span of 10 million, and an id a reply still waits on is skipped. Best
     guess: cycling is safer than ending the session or refusing commands, since a refused resume or continue leaves a
     page paused or a request held. When 64 ids in a row are in use, the command fails with `ids-exhausted` and its
     callback runs, and the drop is counted. A late reply would collide only after 10 million commands, which is not
     reachable. The cap is tested with a span of 3.
  6. Amended text. The text said, in "What scripts see": "A raw command sends one inspector protocol message to a
     controller tab and returns the reply. Its approval review says it grants the admitted inspector powers in that
     tab, including what the other permissions gate. Unknown effect scopes are refused under "Effective target
     scope". Amended 2026-11-11; see Decision Log." It now says what raw reads, that page code and page edits need
     browser script as well, and what page code can do. The text said, in "Permissions": "Browser inspector raw covers
     admitted raw protocol passthrough under "Effective target scope". Its review states that it includes the other
     inspector powers, but never other targets or unverified effect scopes." It now says admitted reads and events,
     that page code needs browser script, and that raw never pauses, intercepts, sets breakpoints, or captures. Both
     were amended with the review round of M9, and their prior text was not logged then.
  7. Amended text. The text said, in "Isolation": "No bridge call blocks the main thread, per ADR-08. Event volume is
     bounded before it reaches the app, and a body past its limit is refused before it is fetched. WebKit's relay of a
     body within the limit crosses the app whole, which the user's ruling of 2026-11-30 accepts as unbounded ingress.
     It measured a main-thread stall of up to 74 ms at 8 MiB. That stall is WebKit's own relay work, which the limits
     bound and ADR-08 allows." Events are not bounded before they reach the app, since WebKit relays each one whole,
     and the text called a relay "allowed" where "ADR Deviations" calls it accepted as unbounded ingress. The bullet
     now says one thing: every message crosses the app whole, the user's ruling accepts it, and uniterm bounds only
     what it asks for, keeps, and forwards. "ADR Deviations" gained an entry that covers every event relay, with the
     rate limits, queues, field caps, and ring caps after the relay, and one measured flood.
  8. Comments and tests. Two comments that narrated milestones now state the rule, and a test that mirrored the switch
     it tested is replaced by one that compares the names a report adds with the private names the commands declare.
     A UI test in `UITests/BrowserRemoteUITests.swift` lists the private capabilities in the running app, receives a
     console message from a watched page, and runs a script with browser script alone that opens no pop-up.
- 2026-12-23: Changed by the user. Untested macOS builds: no hard gate by macOS version. A private capability is not
  turned off because of the macOS build, the WebKit version, or the architecture the app runs on, nor because the
  adapter's sources changed since a record was made. The check of each private class and each selector's type
  encoding stays, at startup and at every call. The compatibility record may note which versions were tried. The
  user revisits a version gate if the capabilities prove brittle, such as by crashing often.
  1. As built, under that decision: a capability is on when any entry of the record passes it, and off when none
     does. So heap snapshot, network throttle, and timezone stay off on every build. A smoke run replaces its own
     build's entry and keeps the others.
  2. `scripts/private-webkit-signatures.sh` reports a Mac's classes and selectors against the table, with no Xcode.
     Reports so far are in `spec/private-webkit-signature-reports.md`.
- 2026-12-28: Changed by the user. Raw drift: only a raw command that drifted is refused, and the rest of raw goes on.
  Raw stays off only when `Runtime.releaseObjectGroup` drifted, since ending raw needs it. Before, any mismatch failed
  the raw attach, by best guess 5 of the 2026-12-01 entry for M9. macOS 27.3 dropped `Canvas.requestNode` and
  `Canvas.requestClientNodes`, which turned all of raw off there. As built, a command that is missing, or whose
  signature differs, is refused as `webkit-changed` before anything is sent, and the smoke driver records it by name
  and goes on.

## References

- [WebKit InspectorBackend](https://github.com/WebKit/WebKit/blob/main/Source/WebInspectorUI/UserInterface/Protocol/InspectorBackend.js):
  upstream registration metadata, checked 2026-11-11; shipped behavior remains an M1 check
- [WebKit Network protocol](https://github.com/WebKit/WebKit/blob/main/Source/JavaScriptCore/inspector/protocol/Network.json):
  body fetch and interception shapes, checked 2026-11-11
- [WebKit process-pool configuration](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/_WKProcessPoolConfiguration.h):
  timezone candidate and process-pool deprecation, checked 2026-11-11
- [WebKit Target protocol](https://github.com/WebKit/WebKit/blob/main/Source/JavaScriptCore/inspector/protocol/Target.json):
  nested targets and worker types, checked 2026-11-11

- [WebKit _WKRemoteWebInspectorViewController.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/_WKRemoteWebInspectorViewController.h):
  runtime method list matches the selectors named, checked 2026-11-30. The header was not fetched
- [WebKit _WKInspectorDebuggableInfo.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/_WKInspectorDebuggableInfo.h):
  runtime method list matches the selectors named, checked 2026-11-30. The header was not fetched

- Findings note: `spec/reports/20261111-wkwebview-automation-vs-cdp.md`
- [ADR-01](../adr/ADR-01-terminal-engine-boundary.md): the pattern for an unstable dependency
- [ADR-03](../adr/ADR-03-restored-state.md): nothing a controller sets is restored
- [ADR-07](../adr/ADR-07-failure-isolation.md): failure isolation
- [ADR-08](../adr/ADR-08-ui-responsiveness.md): no main-thread wait
- [ADR-14](../adr/ADR-14-controller-authority.md): each power is its own permission, for an explicit
  scope
- [ADR-10](../adr/ADR-10-sandboxing.md): no new helper
