# UTERM-068: Browser Content Blocking

**Status:** accepted
**Created:** 2026-11-26
**Updated:** 2026-11-26

## Dependencies

- [UTERM-005](UTERM-005-browser-applet.md) provides the WebKit browser and tab lifecycle.
- [UTERM-053](UTERM-053-browser-tab-work-never-grows-with-the-tab-count-on-the-main-thread.md) constrains per-tab
  work on the main thread. Installing rules for one tab must stay independent of the number of open tabs.
- [ADR-08](../adr/ADR-08-ui-responsiveness.md) governs responsiveness during list reads, downloads, conversion,
  and compilation.
- [ADR-07](../adr/ADR-07-failure-isolation.md) governs processing untrusted rule sources.

## ADR Deviations

- ADR-07, "A design that lets one part's failure end the app states why isolation is not possible there, and
  what bounds the exposure": rule lists are validated and compiled in the app's process. The Decision Log entry
  of 2026-12-08 on ADR-07 states the work, why no helper is used, and the bounds.

## Summary

Add ad blocking to the browser applet through WebKit content rule lists. Start with local WebKit JSON imports and
a temporary per-tab toggle. Use the same compilation and activation path for a bundled starter list, WebKit JSON
subscriptions, and supported EasyList-style filters.

## Motivation

Users need a way to block ads in Uniterm's browser with a starter list and add rules of their own. Each browser tab
already has a WebKit user content controller. A tab-local toggle lets the user recover a broken page while keeping
blocking active in other tabs.

## Design Decisions (Settled)

### All sources use WebKit content rule lists

Local WebKit JSON comes first. The bundled list and JSON subscriptions feed the same path. EasyList-style
sources go through conversion before WebKit compiles them. This order proves rule application before adding new
sources and gives the released feature a list that works out of the box.

**Decided by:** user, 2026-11-26

### The toggle lasts for the life of the tab

Each tab can bypass blocking independently. The toggle lives in tab runtime state. A rebuild of the same tab
retains its setting, and a tab restored after relaunch starts with the default policy.

**Decided by:** user, 2026-11-26

### Changes take effect on navigation

A toggle changes the policy for the next navigation, including a manual reload. The page stays in place until the
user navigates or reloads. A failed subscription update leaves the last working rules available.

**Decided by:** user, 2026-11-26

### When should subscriptions refresh?

Fetch on add, then check once per day while Uniterm is running. Check once when due after launch or wake. Use
conditional HTTP requests when the last accepted version has validators. Treat the accepted source bytes as
authoritative. Compile a replacement under a separate cache identifier. Publish the accepted version and its
source identity, cache reference, and validators as one durable change. A failed update retains the previous
rules and validators. Honor valid server retry delays and back off failed attempts across relaunch. Show the last
successful update and any current error. Navigation can use the last accepted rules while a check runs.

This keeps checking predictable and allows unchanged sources to return a small response.

**Decided by:** proposal-reviewer (autonomous), 2026-11-26

### Which EasyList-style features should the first release support?

Support network blocking, plain CSS hiding, and exceptions whose effects can be faithfully expressed in WebKit.
Exceptions apply within their source. An exception in one imported list cannot override blocking from another
list, including the starter list. Report unsupported filters with counts and examples. Skip an unsupported
positive rule. If an unsupported exception can affect supported rules, omit the affected rules when the effect
can be bounded. Reject the candidate when the effect cannot be bounded and keep any last accepted version.
Conversion stays declarative. Scriptlets and extended selector engines are outside this release.

This supports useful cosmetic coverage while preserving the intended scope of blocks and exceptions.

**Decided by:** proposal-reviewer (autonomous), 2026-11-26

### Which starter list should ship?

Generate an ad-only WebKit JSON starter list offline from a pinned EasyList snapshot. Pin the converter
revision and options. Ship the generated list as a separate resource with its source provenance, license,
and attribution. Use an EasyList snapshot eligible for redistribution under CC BY-SA. Normal builds and
M2 runtime use the checked-in JSON. The converter remains a maintainer tool until M4.

Release a candidate only after the exact packaged asset passes the supported macOS compatibility checks.
Keep related blocks and exceptions in one compiled list. If a later candidate fails, keep the previous
approved asset. If the first candidate cannot meet the checks or its redistribution terms, bring the starter
choice back to review before shipping it.

This uses a maintained source without an opaque prebuilt artifact or a new Uniterm-maintained filter list.

**Decided by:** proposal-reviewer (autonomous), 2026-11-26

### How does the first protected navigation wait for rules?

An allowed main-frame load in a tab with blocking enabled can wait asynchronously for a configured list to
be ready when it has no usable compiled version. Reuse a compatible last accepted version whenever available.
Bound the wait. On failure, show an actionable error so the user can retry or use the existing tab bypass and
navigate manually. Keep the existing page in place and never replay a declined or expired form submission.

This prevents silent unprotected first loads and keeps the rest of Uniterm usable during initialization.
An in-flight import or replacement does not make existing rules unavailable.

**Decided by:** proposal-reviewer (autonomous), 2026-11-26

### Where do imported and subscribed sources apply?

The browser owns one shared catalog and subscription schedule. A browser-wide list manager shows every source
and its status. Users add or remove their own sources there. The browser passes the shared policy explicitly
to new, restored, and pop-up tabs. Moving a tab between panes keeps that policy and the tab's temporary bypass.
Website data stores and clearing website data are independent of the rule catalog.

A tab reads the published list set when it next navigates. Adding, removing, or refreshing a source does not
require a synchronous sweep across open tabs.

**Decided by:** proposal-reviewer (autonomous), 2026-11-26

## Risks

- Medium likelihood, medium impact. A rule can break a site's resources or hide needed controls. Let the user
  bypass blocking in that tab and reload manually.
- Medium likelihood, medium impact. An interrupted download, invalid list, or compilation error can leave a
  subscription without a usable update. Validate a replacement before activating it and keep the last working
  rules on failure.
- High likelihood, medium impact. Some EasyList-style rules cannot be expressed in WebKit JSON. Test the chosen
  subset against representative inputs and report unsupported rules.
- Medium likelihood, medium impact. Large lists can slow navigation if tabs wait for compilation or list changes
  require a synchronous sweep of open tabs. Reuse compiled lists and check that list work leaves the UI responsive.
- Medium likelihood, medium impact. The public compile call parses JSON on the main run loop in current WebKit.
  Measure that synchronous work on the supported macOS baseline and bound input before handing it to WebKit.
- Medium likelihood, medium impact. WebKit installs rules on a live controller. Updating the controller before
  navigation can change requests from the current page. Prove the navigation boundary on the supported macOS
  baseline before relying on it.
- Medium likelihood, medium impact. A bundled snapshot can contain rules with incompatible terms or behavior.
  Check the exact inputs, attribution, conversion report, and deployed WebKit behavior before packaging.

## Milestones

### M1: Local WebKit JSON and per-tab control

**Status:** DONE

Amended 2026-12-08; see Decision Log. The proofs that need macOS 26.0 moved to M5.

- A valid local list compiles and blocks a matching resource. An invalid list reports an error and leaves the
  active rules available.
- The imported JSON remains available to recompile, and a compiled list can be reused after relaunch.
- Changing one tab's toggle leaves other tabs and the current page alone. Manual reload and the next navigation
  apply the chosen policy.
- A pop-up uses the blocking policy for its own tab. A web view rebuilt for an existing tab applies that tab's
  policy before loading again.
- On the macOS the milestone runs on, an ordinary reload and an allowed main-frame navigation apply the chosen
  rules before new-document requests. Toggling without navigating leaves late requests from the current document under
  its existing policy. Existing navigation and form-resend checks still run.
- A canceled or failed navigation cannot leave a retained page under the wrong policy. Cover redirects, a
  download response, same-document history, and restored history in the macOS proof. Bring the navigation
  decision back for review before shipping if public WebKit APIs cannot uphold the reviewed behavior. The
  same proof on macOS 26.0 is M5's.
- A slow provisional load with the opposite blocking state preserves the outgoing document's policy through
  handoff or cancellation.
- Initial rule readiness gates the first allowed load, including a pop-up from a bypassed opener. A timeout,
  tab close, or newer navigation resolves an outstanding wait once and cannot send a stale request.
  Confirmed form resends pass the same readiness check and retain the existing confirmation.
- The browser-wide manager shows imported sources and lets the user remove them. An import in one pane is
  available to another on its next load, and clearing website data leaves the catalog available.
- A representative starter-list input and the largest admitted input fit the main-thread budget on the
  macOS the milestone runs on. The same measurement on macOS 26.0 is M5's. Bound individual and aggregate
  input and stored data before handing lists to WebKit. If a required path cannot meet ADR-07 or ADR-08
  in-process, establish containment or review an explicit deviation before implementation proceeds.

**As built:**

- A rule that matches the document's own address never stops that request. The lists change when the
  main-frame response is allowed, after the document's request is sent, so only the new document's
  subresources and later requests are under the new set. Attaching earlier would stop the document's own
  request, but a response that is then canceled leaves the retained page blocked. See the Decision Log entry
  of 2026-12-08 on the attach point.
- The navigation proof passes on macOS 26.7.3 only. The macOS 26.0 run is M5. See the Decision Log entries of
  2026-12-08 for the attach point, the bounds, and the compile numbers.
- A page restored from the page cache sends no request, so the response decision never sees it. The tab
  reconciles the rules at commit for that case.
- Outgoing-page isolation during a slow provisional load cannot be observed, because the page's own fetch fails
  then. The tests pin the state the load starts with and what an abort restores.
- The first allowed load waits for the catalog. A timeout, a failed list, a newer load, and a tab close each
  resolve the wait once.
- The user docs for the manager and the toggle are in `docs/browser-content-blocking.md`.

### M2: Bundled starter list

**Status:** NOT STARTED

Amended 2026-12-08; see Decision Log.

- A clean installation blocks a resource covered by the starter list without a manual import.
- The starter list uses the same compilation and activation path as a custom list, and both sources can be active.
- On the macOS the milestone runs on, the exact packaged asset compiles, blocks the fixture on the first
  eligible navigation, honors a matching exception, and leaves unrelated content loadable. The UI remains
  responsive while the list initializes. The same checks on macOS 26.0 are M5's.
- The asset has reproducible inputs and conversion options, documented coverage and omissions, and verified
  licensing and attribution.

### M3: WebKit JSON subscriptions

**Status:** NOT STARTED

- A subscription fetches and refreshes a WebKit JSON list using the agreed update policy.
- A successfully compiled replacement applies on subsequent navigation. A failed fetch or compile keeps the
  last working rules available, including across relaunch.
- If a new response fails compilation, its HTTP validators do not supersede the last accepted version's.
  A 304 counts as validation only for a matching accepted version. An in-flight response cannot reactivate
  a removed subscription.
- An interruption between compilation and publication leaves the previously accepted version usable after
  relaunch. A missing or incompatible compiled cache can be rebuilt from its accepted source.
- A restart after publication but before cleanup keeps the accepted version. Storage bounds count staged and
  orphaned versions, and cleanup leaves any generation still in use available.

### M4: EasyList-style sources

**Status:** NOT STARTED

- A supported EasyList-style list converts to WebKit JSON and uses the same compilation and activation path.
- Representative tests cover request exceptions, a cosmetic exception beside an unrelated selector, and an
  unsupported exception that would otherwise leave a broader block active. Tests also cover independent
  sources and a conversion failure retaining the last accepted version.

### M5: Proofs on macOS 26.0

**Status:** NOT STARTED

Amended 2026-12-08; see Decision Log. Split from M1 and M2, which ran on a machine newer than the supported
baseline.

- The navigation boundary proof passes on macOS 26.0. `BrowserBlockingBoundaryTests` covers the two attach
  points, and `BrowserBlockingTests` covers history, redirects, downloads, failed loads, sub-frames, pop-ups, and
  restores through the real tab. The document's own request is outside the boundary, as the Decision Log entry
  of 2026-12-08 on the attach point states, so the run expects no block of it.
- The compile call for the largest admitted input and for the starter list stays inside the ADR-08 budget on
  macOS 26.0. `BrowserBlockingCostTests` prints the numbers, with `UNITERM_BROWSER_TAB_COST` set.
- The exact packaged starter asset compiles on macOS 26.0, blocks the fixture on the first eligible
  navigation, honors a matching exception, and leaves unrelated content loadable. The UI stays responsive
  while the list initializes.

## Decision Log

- 2026-11-26: Review start: four milestones, three settled decisions, four risks, and no live checks or row gates.
  Autonomous design review with one commit at the end. The draft is untracked at checkout HEAD `0bdd0f3`.
- 2026-11-26 — User approved the milestone order, a temporary per-tab toggle, and application on next navigation
  or manual reload. Persistent site exceptions, pane-wide overrides, automatic reload, and a combined reload
  command remain future ideas.
- 2026-11-26: (autonomous) Use daily conditional subscription checks, with validators tied to the last accepted rules.
- 2026-11-26: (autonomous) Convert representable request and plain CSS filters with source-local exceptions and
  diagnostics for unsupported filters.
- 2026-11-26: (autonomous) Ship native JSON generated offline from a pinned EasyList snapshot with an
  attribution and compatibility check.
- 2026-11-26: (autonomous) Bound first-load waiting for configured rules and offer retry or a deliberate tab bypass
  after failure.
- 2026-11-26: (autonomous) Own the source catalog browser-wide, independent of the website data store.

- 2026-11-26: Review gate: user approved all autonomous decisions and asked to test the public WebKit navigation boundary.

- 2026-11-26: User accepted the proposal with the M1 navigation proof in place.

### Navigation proof to date

A localhost probe using public WebKit APIs on macOS 26.7.3 tested three points for attaching a blocking list.
Attaching at navigation-action approval blocked an early image in the incoming page. If the replacement was
canceled at response policy, the retained page's fetch stayed blocked until the previous policy was restored.
Attaching at document commit let the early image reach the server. Attaching immediately before allowing the
main-frame response blocked the early image on navigation and manual reload. Canceling the response left
the retained page's fetch working. The outgoing page's fetch failed during provisional navigation even in the
unchanged-policy control, so that part of the test cannot establish isolation.

Response-time attachment is a candidate for subresources. The initial top-level request has already been
sent at that point. The full M1 proof still needs macOS 26.0 and must cover the top-level request policy,
history, redirects, pop-ups, and the outgoing page through a successful handoff.
- 2026-11-26: Scheduled as UTERM-068 M1-M4 in queue.md.
- 2026-12-08: (run best guess) Split the macOS 26.0 checks into M5. The run had macOS 26.7.3 and no 26.0
  machine. M1's navigation and budget bullets said "supported macOS baseline", and M2's packaged-asset bullet said
  "On macOS 26.0". Both now name the macOS the milestone runs on, and M5 repeats them on 26.0. M5 is queued
  after M2 as its own row.
- 2026-12-08: (run best guess) M1 attaches the rule lists at the main-frame response decision, on the allow
  path only. A page restored from the page cache sends no request and gets no response decision, so the tab
  also reconciles at commit. A failed provisional load restores the committed set. The bypass state is captured
  when a navigation is allowed, so a toggle during a load applies to the next load. Boundary tests in
  `BrowserBlockingBoundaryTests` show attach at action approval blocks the retained page, and attach at commit
  lets early requests through.
- 2026-12-08: (run best guess) M1 bounds: 8 MiB per list, 32 MiB total, 16 sources, 150,000 rules, a 4 MiB
  catalog file, and 80-character names. The compile call on macOS 26.7.3 in a debug build took 1.5 ms for
  1,000 rules, 14 ms for 10,000, 70 ms for 50,000, 140 ms for 100,000, and 210 ms for 150,000 (22.9 MB). The
  per-list bound of 8 MiB sits near 70 ms against ADR-08's 100 ms budget. Lookup took 0.01 to 0.03 ms and
  attach took under 0.01 ms. The longest busy run-loop turn after the call returned was 0.04 to 0.13 ms.
  Compile wall time ran off the main thread at 2.3 to 2.6 s for 150,000 rules. The compiled store is about
  1.8 times the source. No input missed the budget, so no helper process was built.
- 2026-12-08: (run best guess) The catalog file follows ADR-18 P1 to P5 with `{"version":1,"entries":[...]}`.
  Each entry needs a UUID id, because the id names the source and compiled files. An entry the build cannot
  read stays in the file as its exact bytes. A newer version makes the catalog read-only, and the manager says
  so. A file that is not a catalog is set aside under a new name.
- 2026-12-08: (run best guess) The shipped attach point does not cover the document's own request. The
  "Navigation proof to date" text says the full proof must cover the top-level request policy, and it is
  ambiguous whether that meant blocking the request or only leaving it unchanged. The choice is to attach at
  the response and cover subresources only. Attaching at action approval blocks the document's own request
  too, but a response that is then canceled, such as a download, leaves the retained page blocked. The
  boundary tests show both. If the user wants the document's own request blocked, the attach point moves to
  the action step, and a canceled response needs its own restore of the committed set, which the public
  delegate cannot make atomic. A rule that matches a page's address then stops that page only for its
  subresources.
- 2026-12-08: (run best guess) ADR-07 deviation. Two pieces of work run on untrusted list bytes in the app's
  process. The first is the shallow shape check with `JSONSerialization`, which runs on a background task. The
  second is `compileContentRuleList`. WebKit's source for it parses the rule list on the main thread when CSS
  selectors are allowed, then compiles on a background work queue in the same process. Both were established
  from `APIContentRuleListStore.cpp` and from the measurements above, in which the call itself took 210 ms for
  150,000 rules and the compile ended 2.3 s later. Matching runs against the compiled list in WebKit's own
  processes. This was not verified here. No helper process is used, because the compile call and the store are
  WebKit APIs that need the app's own store object, and a helper would need the compiled list moved back across
  a process boundary that WebKit does not offer. The exposure is bounded by 8 MiB and 150,000 rules for one
  list, 32 MiB and 16 sources in all, and a 4 MiB catalog file. The checks bound the time of the main-thread
  part to about 70 ms at the per-list limit. A fault inside WebKit's compile would end the app, since nothing
  contains it. If the user wants isolation, the compile moves to a helper that returns a compiled file,
  and the bounds above stay.
- 2026-12-08: (run best guess) ADR-18 P1 and a newer catalog version. A catalog with a newer `version` uses
  none of its entries. A newer version means the envelope or an entry's meaning changed, so this build cannot
  tell which entries it reads correctly, and the file stays as the newer build wrote it. Carve-out C1 is the
  reading this rests on, since the entries a build can read depend on the version it cannot read.
- 2026-12-08: (run best guess) Rule lists are checked with `JSONSerialization`, not `StrictJSONReader`. The
  trace found two differences. A repeated key reads as its last value in Foundation, and the strict reader
  refuses it. A document nested deeper than 512 levels is refused by Foundation, and by the strict reader
  past 8. For a rule list neither difference reaches WebKit with another meaning. A test pins that a repeated
  key means the last value to both the check and WebKit's compiler, and that a deeper document fails the check
  before WebKit sees it. For the catalog file the repeated key did matter, since an entry read from the last
  value and written back would drop the first. An entry or a file that repeats a key is now kept unread as its
  exact bytes. The strict reader lives in `ControllerPackage`, which `BrowserModel` does not depend on, and
  moving it is UTERM-072's work on the shared scanner. `ContentBlockingStorage.readBounded` repeats the
  bounded read in `ControllerTrust`'s `LockedFile` for the same reason, and both move to the shared target
  with it.
- 2026-12-08: (run best guess) A save of the catalog reads the file again under a lock, off the main thread,
  and applies the one change to what it read, as UTERM-072 designs for the HSTS file. Two builds on one
  folder then keep each other's entries. The room check runs against the file too. The wait for the lock is
  bounded to 5 seconds, and a save that cannot take it fails with a message.
- 2026-12-08: (run best guess) A change to the catalog waits for the catalog's read, so a change cannot be
  lost to the read that follows it. A load that meets a catalog file it could not read reads it again, so the
  failure does not last until relaunch. A move within the page on screen, such as a link to a fragment,
  skips the readiness wait, since no new document replaces the page.
- 2026-12-08: (run best guess) The first allowed load of a tab waits for the catalog with a 10 second bound.
  A timeout or a failed list shows a notice and sends no request. A later load
  tries again.
- 2026-12-08: (run best guess) The manager is a Window menu command, "Content Blocking Lists...", and the
  toggle is a Browser menu command plus a toolbar button. The toolbar button shows blocking on or off for the
  selected tab only.

## References

- [EasyList repository licenses](https://easylist.to/pages/licence.html)
- [HTTP caching and validation](https://www.rfc-editor.org/rfc/rfc9111.html)
- [HTTP Retry-After semantics](https://www.rfc-editor.org/rfc/rfc9110.html#name-retry-after)
- [WebKit's rule-list store implementation](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/APIContentRuleListStore.cpp)
- [WebKit's content extension backend](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/contentextensions/ContentExtensionsBackend.cpp)
- [Apple's WebKit content rule list store](https://developer.apple.com/documentation/webkit/wkcontentruleliststore)
- [Apple's content blocker format](https://developer.apple.com/documentation/safariservices/creating-a-content-blocker)
- [AdGuard's Safari converter and limitations](https://github.com/AdguardTeam/SafariConverterLib)
