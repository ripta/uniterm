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
  of 2026-12-08 on ADR-07 states the work, why no helper is used, and the bounds. A subscription's HTTP exchange
  also runs in the app's process, through `URLSession`. The Decision Log entry of 2026-12-08 on the fetch states
  the bounds.
- ADR-08, "the main thread never does work that can take more than 100 ms": a list that WebKit compiles on the
  main thread can take more than 100 ms to start. The worst measured call is 210 ms for 150,000 rules, and no
  check bounds it below 100 ms for every list shape. A subscription makes it reachable without a user at the
  keyboard. The Decision Log entry of 2026-12-09 on the compile cost of a fetched list states who can trigger
  it, when, and what bounds it.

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

Amended 2026-12-08; see Decision Log.

Generate an ad-only WebKit JSON starter list offline from a pinned EasyList snapshot. Pin the converter
version and options. Ship the generated list as a separate resource with its source provenance, license,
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
  of 2026-12-08 on the attach point. The same holds for every later load in the tab, since each compiled
  list ends in a rule that exempts top-frame documents and pop-ups. A rule that names the document type for
  child frames still blocks a frame. See the Decision Log entry of 2026-12-08 on the exemption.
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

**Status:** DONE

Amended 2026-12-08; see Decision Log.

- A clean installation blocks a resource covered by the starter list without a manual import.
- The starter list uses the same compilation and activation path as a custom list, and both sources can be active.
- On the macOS the milestone runs on, the exact packaged asset compiles, blocks the fixture on the first
  eligible navigation, honors a matching exception, and leaves unrelated content loadable. The UI remains
  responsive while the list initializes. The same checks on macOS 26.0 are M5's.
- The asset has reproducible inputs and conversion options, documented coverage and omissions, and verified
  licensing and attribution.

**As built:**

- The starter list is the catalog's built-in source. It has a fixed id, comes first, is never written to the
  catalog file, cannot be removed, and counts toward the 16-source and 32 MiB bounds. It is prepared on every
  load path, including a catalog that could not be read and one from a newer build. A missing or damaged asset
  shows as a failed row and fails readiness.
- The converter is `EasyListConversion`, run by `EasyListTool` through `make starter-list`. The asset is 62,574
  rules in 7,909,067 bytes. The compile ran on macOS 26.7.3 only. The macOS 26.0 run is M5's. See the Decision
  Log entry of 2026-12-08 on the fit.
- The packaged-asset test routes real hosts to the fixture server through a test proxy, because the asset's
  rules are host-anchored. It first evaluates the asset's rules against its URLs, so a pin bump that removes
  one fails with a message to pick another.
- The UI tests cover a clean install blocking a generic path rule on the first load, and the manager
  showing the built-in row ready and not removable. Most rules are host-anchored, so the exception check
  routes real hosts to the fixture server through a test proxy, and the block check uses a host-free rule.
  Both tests first evaluate the asset's rules, so a pin bump that removes a fixture says to pick another.
- Every compiled list ends its blocks with a rule that exempts top-frame documents and pop-ups, so a bare
  rule never stops a page from loading as the top document, on the first load or a later one. See the Decision
  Log entry of 2026-12-08 on the exemption.
- UI tests launch with the starter list off by default, so no UI test waits for its compile.
- Nothing is bounded-dropped yet. A converter run that meets an exception it cannot bound fails. M4 makes the
  choice to drop the affected rules.
- A sidecar file beside the asset carries its hash, bytes, rules, snapshot, and converter version, so a launch
  can show the row and find the compiled copy without reading 7.5 MiB.

### M3: WebKit JSON subscriptions

**Status:** DONE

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

**As built:**

- A subscription is a catalog entry of kind `webkit-json-subscription`. It carries the accepted version's hash,
  bytes, and rules, plus the address, the validators, `updated`, `checked`, `failures`, `retry`, and `error`. The
  catalog version stays 1. A build from before this entry reads none of it and keeps it as bytes. See the Decision
  Log entry of 2026-12-08 on the entry.
- The fetch is `URLSessionContentFetcher`, behind `ContentBlockingFetching`. The session is ephemeral, with no
  cookie, credential, or cache. Redirects go through the address policy, at most five. The 8 MiB bound is counted
  on decoded bytes as the body streams. A fetch ends at the idle and total timeouts and at a deadline the
  injected scheduler fires. The tests run the live fetcher against `FixtureServer`.
- Production takes https only. Step 0 showed that `URLSession` reaches a plain-http fixture on `127.0.0.1` from the
  test process. A debug build takes plain http for loopback hosts when `UNITERM_BROWSER_SUBSCRIPTION_HTTP` is
  `loopback`. The UI test shows the app's own transport settings allow that.
- The schedule belongs to the catalog. One timer waits for the earliest `retry`. A check runs when it is due after
  launch, at the timer, and after a wake notification. Checks run one at a time, and none visits a tab.
- An attempt writes its start before the fetch, with `failures` plus one and the backoff as `retry`. A crash in a
  compile meets the backoff on the next launch. A failure keeps the accepted version, its validators, and its
  compiled list. A 304 validates only a request that carried a validator, and an entity tag that differs is a
  failure.
- A replacement compiles under its own name and is published by one catalog write that names the new hash, source
  file, validators, and attempt record together. The write is a compare-and-swap on the accepted hash. A removed
  subscription answers `gone` and a changed one `superseded`, and neither writes anything.
- Cleanup removes the unnamed source files, and a replaced compiled list once no page holds it. A launch removes
  every source file and compiled copy the catalog does not name. With an entry this build cannot read, a launch
  removes only the files of subscriptions it knows.
- The manager has Subscribe, a sheet for the address, a status that reads Ready, Ready, checking, or Ready, update
  failed, and a detail under the table.
- The user docs are in `docs/browser-content-blocking.md`. The UI tests for the sheet, a refused address, and a
  failed update are in `BrowserBlockingUITests`, which passed in full on macOS 26.7.3.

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
  of 2026-12-08 on the attach point states, so the run expects no block of it on the first load or on any
  later load in the tab, and none of a pop-up's. The run also checks that a frame document at an address a
  rule covers is still blocked.
- The compile call for the largest admitted input and for the starter list stays inside the ADR-08 budget on
  macOS 26.0. `BrowserBlockingCostTests` prints the numbers, with `UNITERM_BROWSER_TAB_COST` set.
- The exact packaged starter asset compiles on macOS 26.0, blocks the fixture on the first eligible
  navigation, honors a matching exception, and leaves unrelated content loadable. The UI stays responsive
  while the list initializes.
- The starter list compiles on every clean launch, so a deterministic WebKit compile fault on the shipped
  asset would end the app at each launch of a fresh install on that macOS version. The run compiles the
  packaged asset from an empty store on macOS 26.0 in a launched app, and the app stays running. M2 proved
  this on macOS 26.7.3 only.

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
  cost test's 50,000 rules took 70 ms. The starter asset, with 62,574 rules in 7.9 MB, took 87.4 to 93.4
  ms over five runs, so the 8 MiB bound alone does not set the figure. The rule shape does. Against ADR-08's
  100 ms budget, the byte and rule bounds are not shown to hold under 100 ms for every list shape. Lookup took 0.01 to 0.03 ms and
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
  list, 32 MiB and 16 sources in all, and a 4 MiB catalog file. The measured main-thread part is 70 ms for
  50,000 rules and 87.4 to 93.4 ms for the starter asset at 99% of the per-list byte limit. No check bounds
  it below 100 ms for every shape of list within the limits. A fault inside WebKit's compile would end the
  app, since nothing contains it. For an import, that is the user's own action. The starter list is
  different. It compiles on every clean launch, so a deterministic compile fault on the shipped asset
  would end the app at each launch of a fresh install on that macOS version. The asset is proven only on
  macOS 26.7.3 until the macOS 26.0 run in M5, which carries a check for it. If the user wants isolation, the compile moves to a helper that returns a compiled file,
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
- 2026-12-08: (run best guess) The starter list is made from the EasyList general, ad server, third-party,
  specific, and allowlist files, with the adult list's ad server, third-party, specific, and allowlist files.
  25 files in all, each pinned by hash at one commit. EasyPrivacy, the annoyance lists, and the adult lists'
  non-ad files are left out. "Ad-only" read as ads and ad servers. The adult ad lists are ad lists, and a clean
  install should cover the sites that use them. If the user wants them out, drop five inputs from the pin.
- 2026-12-08: (run best guess) The EasyList repository has no licence file. The terms are on the licence page,
  read on 2026-12-08, which offers CC BY-SA 3.0 or GPL v3 or later. The starter list takes CC BY-SA 3.0. The
  pin records the page, the date, and the choice. `ThirdParty/easylist/LICENSE` holds the page's statement and
  the legalcode, fetched and hash-checked. `NOTICE` holds the attribution, the changes, and that uniterm's own
  licence does not cover the list. `make licenses` copies both into the app's licence folder and fails when the
  licence hash differs from the pin. The terms can be met, so the milestone needed no review before shipping.
- 2026-12-08: (run best guess) A block with no `resource-type` and a block that is only third-party omit the
  type list. WebKit then matches every type, including pop-ups and child frames, which is what the filters mean.
  Writing every type out put the asset over the 8 MiB bound. `$subdocument` filters become a `document` rule
  with `load-context` `child-frame`, plus the typed rule, since WebKit has no sub-document type. A filter for
  the `object` type is skipped, since WebKit never loads one, and a `$~object` is read as no option.
- 2026-12-08: (run best guess) A host-anchored pattern, `||host^`, becomes `^[^:]+://([^/]+\.)?host[:/]`. It
  uses no alternation and no `{n}`, which WebKit's regex subset does not take. Domains in `$domain=` become
  `if-domain` or `unless-domain` with a leading `*`. A filter that mixes the two forms, or one with a domain
  WebKit cannot match, is skipped and counted in the report.
- 2026-12-08: (run best guess) A converter run fails when an exception cannot be bounded to the rules it
  affects. This run had none, so the report reads "unbounded exceptions: 0". The bounded drop, which omits the
  affected rules, is M4's, since this milestone's converter stays a maintainer tool.
- 2026-12-08: (run best guess) Hiding rules are grouped by their domain set and split into 250 selectors per
  rule. A hiding exception becomes its own rule after the group it covers. A selector outside the plain CSS
  list is skipped and counted.
- 2026-12-08: (run best guess) Fit of the starter list on macOS 26.7.3 in a debug build, compiled as the
  catalog compiles it, with the exemption rule added. The asset is 7,909,067 bytes against the 8 MiB bound,
  with 62,574 rules. Five runs of `BrowserBlockingCostTests` in separate processes gave a compile call on
  the main thread of 87.425, 89.402, 89.858, 92.342, and 93.392 ms against ADR-08's 100 ms. That is a
  count of 5, a minimum of 87.4 ms, a median of 89.9 ms, and a maximum of 93.4 ms. An earlier set of five,
  taken before the compile text kept each rule's own bytes, gave 85.6 to 90.0 ms. The wall time was 1.79 to
  1.87 s against the 10 s wait. The longest busy run-loop turn after the call was 0.053 to 0.839 ms, a
  lookup 0.014 to 0.020 ms, and the compiled store 27,552,627 bytes. The first measurement, before the
  exemption and the trailing-separator fix, was 84.5 ms for 62,544 rules in 7,905,331 bytes. No bound was
  raised and no fallback, such as tighter grouping or dropping hiding rules, was needed. The margin to the
  100 ms budget is about 7 ms at the maximum. `StarterListPinTests` holds a ceiling of 8,000,000 bytes and 63,000 rules
  with no gate, so a pin bump that grows the asset says to rerun the gated cost test and record it
  before the ceiling moves.
- 2026-12-08: (run best guess) The starter id is a fixed UUID and its name is "Starter list (EasyList)". Its
  compiled copy is named by the id and the asset hash, so a changed asset leaves a stale copy, and the next
  launch removes it unless the catalog is read-only. A user's quota is 15 lists, with the starter list's bytes
  taken from the 32 MiB total. The debug environment value `UNITERM_BROWSER_STARTER_LIST=off` leaves the list
  out, and UI tests set it unless a test asks for it, so no UI test waits for a 2 second compile. The
  variable exists in debug builds only.

- 2026-12-08: (run best guess) A rule list no longer blocks a page's own document, on any load. The work
  found that M1's attach point only delayed the effect. The lists stay installed in the tab after the first
  response, so every later top-level request, a clicked link for one, was matched too. A rule that names no
  resource type matches the document type in WebKit, and 52,138 of the starter list's 56,340 block rules named
  none. A trace test loaded one page and then navigated the top level to an address that a bare rule
  matched. On the unchanged code it failed, even for the first load, since a tab built with the lists installed
  has them for its first request. In EasyList a bare filter never matches the main document, so the shipped
  behavior contradicted the text of M1's As built block, this log, M5, and the user doc. The choice is to
  make the text true for every source. The compile text of every list that holds a `block` rule gets one rule
  right after its last `block`. It is `ignore-previous-rules` for `document` and `popup` loads in the top
  frame. A pop-up needed `popup` in the type list, since a bare rule matched it too. `ignore-previous-rules`
  reaches the rules of its own list only, and every kind of rule in it, so a hiding rule that stood before
  it lost to it on the same page. Trying the exemption at the end of the list hid nothing, and the hiding
  test failed, so the rule goes after the last `block` and hiding rules from before that point move to just
  after it. Other rules before the exemption that match a top document, such as `make-https`, lose to it
  too. A list with no `block` rule is compiled as it is. The stored source, its hash, its byte count, and its
  rule count stay as written, so the bounds apply to the source. The compiled name carries a format number,
  so a copy compiled earlier is never reused, and the starter list's old copy is dropped at the next
  launch. A rule for child-frame documents still blocks the frame, and so does a bare rule. If this is wrong,
  a WebKit JSON author can no longer block a whole page from loading as the top document, and a
  `make-https` rule placed before a `block` loses to the exemption for top documents. Tests:
  `BrowserBlockingTopLevelTests` and the starter asset's top-level and frame checks in
  `BrowserStarterListTests`.
- 2026-12-08: (run best guess) The starter list's separator gap is closed. An ABP separator, `^`, also
  matches the end of the address. The converter's class `[^a-zA-Z0-9_.%-]` does not, so a pattern that ends
  in a separator missed an address that ends there. Of the 53,240 patterns in the pinned inputs that end in
  `^`, 53,215 are a host followed by `^`, where an address always has a path, so nothing is lost. The other
  25 are 22 blocks and 3 exceptions. One exception is a request exception for a `Promo-Banner-Ad.png`
  address that ends in `^`, and the other two are pop-up exceptions. A block stayed active for an
  address that ends at `.png`, which over-blocks against EasyList. Each such
  pattern now yields a second rule that ends the address in place of the separator. The converter version
  moved to 2, the asset gained 30 rules and 3,736 bytes, and the pin was recorded again. The counts come
  from a scan of the inputs that ignores a few option forms, so they are close and not exact.
- 2026-12-08: (run best guess) Amended "Which starter list should ship?". It said "Pin the converter
  revision and options". The work pins a converter version number, which `EasyListConverter` carries and
  the pin and the sidecar record, together with the canonical options. The reading of "ad-only" is
  EasyList proper, with its adult-site ad sections included, and nothing from EasyPrivacy or the annoyance
  lists. Dropping the adult sections means removing the five `easylist_adult` inputs from the pin and
  recording the list again. The pin test holds the exact list of input paths, so a widening needs a person
  to change the test.
- 2026-12-08: (run best guess) Input 25, `easylist_adult/adult_allowlist_popup.txt`, is empty at the pinned
  commit, and the repository's template still includes it. It stays in the pin with the hash of the empty
  string and a comment that says so. A later snapshot that fills it is then read by the bump.
- 2026-12-08: (run best guess) `BrowserServices.live` defaults to no starter list. Three package tests that
  build the live services compiled the 7.9 MB asset and left a 27 MB store each run. Only the app asks for
  the list, with `starterList: true`.

- 2026-12-08: (run best guess) Subscriptions take https only. A debug build adds plain http for loopback hosts
  through `UNITERM_BROWSER_SUBSCRIPTION_HTTP=loopback`, so a test and a UI test reach their own server. The
  settled decision names no scheme, and a list fetched over plain http can be rewritten on the way. If the user
  wants plain http for any host, the policy gains a case and a manager warning.
- 2026-12-08: (run best guess) The entry. A subscription is a catalog entry of its own kind,
  `webkit-json-subscription`, with the M1 keys plus `url`, `etag`, `modified`, `updated`, `checked`, `failures`,
  `retry`, and `error`. An absent value is written as null. The catalog version stays 1, since ADR-18 gives a new
  kind of entry no new version. An M1 build keeps the entry as bytes and acts on none of it. A field outside its
  bound makes the whole entry unread: an address over 2,048 bytes or with a user name, a tag over 512 bytes, a date
  over 64, a non-ASCII value, or an error over 200 characters. The address check at read time covers its shape
  only. The scheme policy applies at fetch, so an entry stays readable under a stricter policy. A subscription's
  source file is named `<id>-<hash16>.json`, so a replacement is staged beside the accepted version. The compiled
  name stays `<id>-<hash16>-f1`.
- 2026-12-08: (run best guess) Retry state lives in the entry. `retry` is the earliest time of the next attempt, a
  day after a success and the backoff after a failure. Backoff is 1, 2, 4, 8, and 16 hours, then 24. A valid
  `Retry-After`, in seconds or an HTTP date, lengthens the wait and never shortens it, capped at 7 days. A saved
  time past 7 days from now is clamped on read. The write of the attempt's start, with `failures` plus one,
  comes before the fetch, so a compile fault on a hostile list meets a backoff on the next launch and not a
  crash loop. If that write fails the check does not run, and the error says so.
- 2026-12-08: (run best guess) `updated` is the last time a check ended well, whether it found new rules, found
  the same bytes, or got a 304. The manager shows it as "Last successful update". A 304 never changes the stored
  validators. A 200 with the accepted bytes takes the validators the server named for them and compiles nothing.
  A response that fails compilation or the check leaves the validators as they were.
- 2026-12-08: (run best guess) Source identity is the entry's id and its address as typed, less the fragment, with
  the scheme and host in lower case. A redirect never changes it, and a second subscription for the same address
  is refused. A subscription's name is its host and path. A failed first fetch, check, or compile adds no row.
  There is no Check Now command.
- 2026-12-08: (run best guess) Storage. A replacement needs room for the accepted version, the new one, and every
  file in the folder that no entry names, under 32 MiB. A catalog near the bound cannot update, and the error says
  so. Orphaned compiled copies are not sized, since the bounds count source bytes. "In use" for a compiled list
  means named by the catalog, or still held by a page. A launch sweep also removes the temp files a killed
  write leaves, which carry the atomic writer's marker. That is safe beside a second instance, since every
  write holds the lock the sweep holds. A replaced compiled list waits on a weak reference and is
  removed by a later cleanup or the next launch's sweep.
- 2026-12-08: (run best guess) The schedule runs from launch with no pane open, and only while a subscription
  exists. The wake notification is an injected subscription, and the live one uses
  `NSWorkspace.didWakeNotification`. Two running instances on one folder each check on their own. The loser of a
  compare-and-swap keeps its in-memory version until relaunch. A compiled copy that the other instance
  removes or discards never costs the running one its rules. Its published lists are in memory, and only a
  launch or a retry runs `prepare`, which compiles the saved source again when the compiled copy is gone.
- 2026-12-08: (run best guess) ADR-07 and the fetch. The app's process makes the HTTP request, reads the
  response, and holds the body, all through `URLSession`. No helper is used, since the system framework does
  the parsing, and the body reaches no parser of ours before the same shallow check an import takes. The bounds
  are 8 MiB of decoded bytes counted as the body streams, five redirects that stay on https, 30 seconds
  with no byte, 120 seconds in all, and one fetch at a time. A fault in the framework's parser would end the app.
  Isolation is not possible for the fetch as ADR-10 allows helpers. A helper that fetches needs network access
  of its own. It would be a helper under ADR-10's last bullet, with the App Sandbox traded for a weaker bound,
  and the compile would still run in the app, which owns the store. The option not taken is a fetching helper
  that returns the bytes after the same size cap and the shallow check, so a parser fault ends the helper and
  not the app. It would cost a second entitlement set, a descriptor protocol, and a restart policy. That is a
  run best guess, and the user can ask for it.
- 2026-12-08: (run best guess) Cost against ADR-08. A check's fetch, file work, and check of the bytes run off the
  main thread. The main thread runs the compile call, as for an import, and a check that finds new rules
  does it once. The schedule never walks tabs, and a tab takes a new list when it next loads.
- 2026-12-09: (run best guess) The schedule reads every retry time through a clamp. A clock that was far ahead
  when a check saved its retry time, and was then set right, made the retry a year away, and the timer and the
  wake handler waited for it. A test showed the park. The clamp to 7 days now runs at load and again at every
  scheduling pass, so a wake after a time sync re-arms from the corrected time.
- 2026-12-09: (run best guess) Compile cost of a fetched list. An unattended check can reach the compile call
  on the main thread, with no one waiting, on the daily timer, at launch, or after a wake. A server that sends
  a valid list of the costly shape causes it. Debug build on this machine, five samples each, compile call in
  ms, lowest to highest. Plain rules: 30,000 took 22.0 to 24.3, 50,000 took 38.2 to 41.3, 100,000 took 76.6 to
  77.4, and 150,000 took 114.1 to 116.7. Host rules with a third-party trigger: 50,000 took 63.3 to 68.9,
  75,000 took 95.6 to 98.4, 100,000 took 126.9 to 128.5, and 150,000 took 191.9 to 193.2. Wildcard rules: 30,000
  took 29.6 to 31.5 and 50,000 took 49.7 to 54.0. Rules with three domain conditions: 10,000 took 19.2 to 19.7,
  25,000 took 48.8 to 49.9, 50,000 took 98.8 to 105.5, and 62,500 took 120.4 to 122.9. Hiding rules with three
  selectors: 10,000 took 15.8 to 16.8, 25,000 took 42.4 to 43.2, 50,000 took 84.3 to 86.0, and 75,000 took
  127.6 to 131.8. The shipped starter list, 62,574 real rules, took 87.4 to 93.4. The cost is close to linear in
  rule count, from 0.76 ms per 1,000 plain rules to 2.0 ms per 1,000 domain-conditioned rules. The 100 ms point
  falls at about 50,000 domain rules, 58,000 hiding rules, 78,000 host rules, and 130,000 plain rules. Real
  lists sit at 62,500 rules and 90 ms, above the point for two of the shapes. No bound on rule count, byte
  count, or the count of one rule kind keeps every shape under 100 ms and still admits the starter list. A
  lower bound would refuse real lists, and a bound per kind would be a guess about shapes not measured. So no
  lower bound is built, and ADR-08 is a recorded deviation. Imports keep their bounds. The options not taken
  are a lower per-list bound for fetched lists, which refuses real lists, and a compile in a helper, which
  WebKit's store does not allow. The exposure is bounded by 150,000 rules and 8 MiB per list, one fetch at a
  time, and at most one compile per check. The worst stall is about 210 ms, once per check, for a list the
  user chose to subscribe to.

## References

- [EasyList repository licenses](https://easylist.to/pages/licence.html)
- [HTTP caching and validation](https://www.rfc-editor.org/rfc/rfc9111.html)
- [HTTP Retry-After semantics](https://www.rfc-editor.org/rfc/rfc9110.html#name-retry-after)
- [WebKit's rule-list store implementation](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/APIContentRuleListStore.cpp)
- [WebKit's content extension backend](https://github.com/WebKit/WebKit/blob/main/Source/WebCore/contentextensions/ContentExtensionsBackend.cpp)
- [Apple's WebKit content rule list store](https://developer.apple.com/documentation/webkit/wkcontentruleliststore)
- [Apple's content blocker format](https://developer.apple.com/documentation/safariservices/creating-a-content-blocker)
- [AdGuard's Safari converter and limitations](https://github.com/AdguardTeam/SafariConverterLib)
