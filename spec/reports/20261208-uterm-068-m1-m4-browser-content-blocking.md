# UTERM-068 M1-M4: browser content blocking

The only row of the `/work-queue` run of 2026-12-08, started with no arguments.

## Run state

The row starts after the commit "End a crashed app's exec programs, and wake its stopped sessions". A snip commit
sits on top of it and is the run's base.

| Milestone | Run status |
|-----------|------------|
| UTERM-068 M1 | DONE |
| UTERM-068 M2 | DONE |
| UTERM-068 M3 | DONE |
| UTERM-068 M4 | DONE |

The row is serial, on `develop`, in the main checkout. The run has no pins.

Held rows: `UTERM-060 M5` and `UTERM-060 M7`. `make ci-waiting-evidence` reported both as WAITING when the run
planned. The second first-try measurement stood at 34 of 50 runs.

## Best guesses from the plan

Each rests on the document named.

- The browser compiles into its own `WKContentRuleListStore(url:)`. The default store is shared with the Markdown
  viewer, which is hidden shared state under `CLAUDE.md` "Applet Attributes". If wrong, the browser moves to the
  default store and its identifiers need a prefix.
- A pop-up starts with the default policy, not its opener's bypass. M1 says "a pop-up uses the blocking policy for its
  own tab". If wrong, the pop-up init copies the opener's flag.
- The per-tab toggle is a toolbar button and a Browser menu command. The tab context menu is window-owned and extends
  only through markers, and a new hook there is a cross-applet contract change that `CLAUDE.md` keeps for proposals.
- No tab-move work is built. No move between panes exists, and no M1 check names one. The policy rides the tab object.
- The catalog file is an internal version. It starts at 1 and follows ADR-18's P1 to P5, with one entry per source.
  ADR-18 is `proposed`. If the user rejects ADR-18, the reader may simplify.
- The EasyList converter is written here. AdGuard's SafariConverterLib is GPL and would be a new dependency in the
  app at M4. "Pin the converter revision" becomes a converter version constant and options in `starter-list.pin`.
- The EasyList snapshot is taken under CC BY-SA. M2 verifies the terms before the asset is committed, and blocks if
  they cannot be met, as the starter-list decision says.
- M4 converts in a sandboxed helper, per ADR-07 and ADR-10. WebKit JSON validation stays in-process, off the main
  thread, behind a byte bound.
- ADR-13 does not apply to subscriptions. A fetched list is a document format, not a wire to a deployed program.
- The readiness wait is 10 seconds, injected, pending M1's measurement.
- The macOS 26.0 proofs split into a new milestone, M5, by amendment, with its own queue row. This machine runs
  26.7.3. M1 and M2 become `DONE` on 26.7.3 results.
- If compile misses the ADR-08 budget, the admitted bound drops first. A compile helper that writes the browser's rule
  store is the second guess, recorded as an ADR-10 deviation.
- "Changes take effect on navigation" and "The toggle lasts for the life of the tab" are the user's decisions. If
  public WebKit cannot uphold them, the run writes a Pending override and blocks the row.

## Check scope

The project has no suite map, so its Test Scope rule in `CLAUDE.md` governs. Each milestone runs `make lint`,
`make check`, `make test-package`, and the UI classes the plan names. The full UI suite runs only if a shared UI test
helper changes.

## M1: Local WebKit JSON and per-tab control

Commit: "Block content in the browser from imported WebKit rule lists".

### What was built

- A browser-wide catalog in `BrowserServices`, stored under `Browser/ContentBlocking/`. The catalog file is
  `{"version":1,"entries":[...]}`, one entry per source. An entry this build cannot read is kept as exact bytes.
- A browser-owned `WKContentRuleListStore(url:)`. Compile identifiers carry the source ID and a content hash.
- `TabBlocking` on each tab. Rules attach when the main-frame response is allowed, and reconcile at commit for
  page-cache restores. A failed provisional load restores the committed set. The bypass is captured when a navigation
  is allowed, so a toggle during a load applies to the next load.
- A readiness gate on the first allowed load, with a 10 second injected timeout.
- A toolbar shield button, a Browser menu command "Toggle Content Blocking in This Tab", and a Window menu command
  "Content Blocking Lists…" that opens the manager.
- `docs/browser-content-blocking.md`.
- The proposal gained M5, "Proofs on macOS 26.0", and `queue.md` gained its row.

### Proofs, on macOS 26.7.3 in a debug build

The navigation proof passed. No decision the user made needed an override.

| Rules | Source size | Compile call on the main thread |
|-------|-------------|---------------------------------|
| 1,000 | 150 KB | 1.5 ms |
| 10,000 | 1.5 MB | 14 ms |
| 50,000 | 7.6 MB | 70 ms |
| 100,000 | 15.2 MB | about 140 ms |
| 150,000 | 22.9 MB | about 210 ms |

Lookup took 0.01 to 0.03 ms. The compiled store is about 1.8 times the source. A 150,000-rule compile took 2.3 to
2.6 s of wall time off the main thread. Bounds: 8 MiB per list, 32 MiB total, 16 sources, 150,000 rules, a 4 MiB
catalog file, 80-character names.

Reproduce with `UNITERM_BROWSER_TAB_COST=1 make test-package-select PACKAGE_TESTS='BrowserBlockingCostTests'`.

### Checks and scope

The plan's scope ran unchanged. Nothing widened. The reach check was not delegated: the catalog is persisted data
by design, the plan said so, and the project's Test Scope rule decides the UI scope either way.

- `make lint` and `make check`: pass.
- `make test-package`: pass, 15.3 minutes, after the review fixes. Two edits followed it: a formatter pass on
  `BrowserTab.swift` and the removal of one `nonisolated`. `BrowserBlockingTests`, `BrowserBlockingBoundaryTests`,
  `ContentBlockingTests`, `BrowserToolbarLayoutTests`, and `BrowserGateTests` passed after them. M2's full run covers
  the rest.
- `make test-app-select UI_TESTS='BrowserBlockingUITests BrowserUITests BrowserPageUITests'`: 28 of 29 on the first
  run that started. The failure was a wrong expected name in a new test. `BrowserBlockingUITests` then passed 4 of 4,
  twice.
- Three earlier UI runs never started. Each failed with "Timed out while enabling automation mode" until the user
  re-authenticated Touch ID. The user ruled that a run never blocks on UI tests.
- The coordinator viewed the kept screenshots: the toolbar with blocking on and off, and the manager with an imported
  row. They look right. The manager's note reads "with 1 rules", which M2 fixes.

Test cost: `BrowserBlockingUITests` runs 4 tests in 34 seconds. The package suite grew from about 14 to 15.3 minutes.
The project has no `make test-cost` target.

### Best guesses during M1

- **Attach point.** Rules attach at the main-frame response, not at navigation-action approval. Action-time attach
  blocks requests of the page being left, which breaks "Changes take effect on navigation". The cost is that a rule
  matching the document's own request never stops it. Subresources are covered. The proposal's "Navigation proof to
  date" asked the proof to cover the top-level request policy, and the As built block, M5, and the user doc now state
  the limit. If the user wants document requests blocked, `TabBlocking` and the gate change.
- **Outgoing-page isolation** during a slow provisional load cannot be observed, since the page's own fetch fails
  then. The tests pin the state a slow load starts with and what an abort restores.
- **In-process compile.** The proposal has an ADR-07 deviation entry. WebKit parses a rule list on the main thread and
  compiles on a work queue in the app's process. The bounds are the stated exposure limit. Where WebKit matches rules
  was not checked.
- **`JSONSerialization`, not the strict reader.** The strict reader sits in `ControllerPackage`, which `BrowserModel`
  cannot depend on. A traced difference in repeated keys was real for the catalog file, so an entry or file that
  repeats a key is kept unread. For rule lists, the check and WebKit read a repeated key the same way.
- **A newer catalog version** uses none of its entries and is left untouched, under ADR-18's carve-out C1.
- **Same-document navigation** skips the gate. The check treats a GET to the current address plus a fragment as
  staying in the document. If WebKit treats such a load as a new document, that load skips the readiness wait.
- **Saves re-read the file under a lock.** The lock waits up to 5 seconds under contention.
- **Manager placement.** The manager is a Window menu command.

### Review findings

All were fixed unless noted.

- The boundary proof exercised a copy of the tab's bookkeeping. Redirect, download, refused load, failed load, slow
  load, step back, restored history, and a sub-frame response now run through a real tab. Each guarded line was
  removed once to see its test fail. A canceled response is still proven only by the probe.
- The top-level request limit was unstated. It is now recorded, as above.
- An import or remove before the catalog loaded could overwrite the stored catalog.
- Two builds running at once could overwrite each other's entries.
- A catalog that failed to read blocked every load until relaunch.
- A UI test raced a "not requested" count against a parallel image load.
- A fragment link showed "Did not load" when the lists had failed. Traced and confirmed.
- ADR-07 had no statement for the in-process compile. `adr-impact` reported it as PLAUSIBLE.
- ADR-18 P1 and the newer-version catalog: ADVISORY, since ADR-18 is `proposed`. Recorded in the Decision Log.
- The new UI tests wrote screenshots to a temp folder nothing cleaned. They now use `keepForReview`.
- `TabBlocking.holdsLists` is an internal accessor only tests use. Left as is.

No ADR candidate passed the bar. No bug outside the milestone was found.

### Left for the user

- The macOS 26.0 proofs, now M5.
- The freeze check flags amendments to UTERM-003, UTERM-017, and UTERM-042 with origin `other`. This run did not make
  them and did not touch them.
- `proposals.py check` reports Pending overrides on UTERM-048, UTERM-052, and UTERM-053, which are `implemented`.

## M2: Bundled starter list

Commit: "Ship an EasyList starter list, and keep rules off a page's own load".

### What was built

- `EasyListConversion` and the `EasyListTool` maintainer executable convert EasyList to WebKit JSON. The app links
  neither.
- `starter-list.pin` pins 25 EasyList inputs at one commit, with hashes, the licence text's hash, the converter
  version, and the options. `make starter-list` verifies them and reproduces the asset. `make record-starter-list`
  rewrites the pin.
- The asset ships as a `BrowserApplet` resource with a sidecar. It is the catalog's built-in source: a fixed id,
  first in the set, never written to the catalog file, not removable, and counted against the user's room. Users get
  15 lists.
- `BrowserServices.live` leaves the starter off by default. Only the app turns it on. A debug-only
  `UNITERM_BROWSER_STARTER_LIST=off` turns it off, and `launchApp` in the UI tests sets that unless a test asks.
- Licence: EasyList's licence page offers CC BY-SA 3.0 or GPL v3 or later. The run took CC BY-SA 3.0.
  `ThirdParty/easylist/` holds `LICENSE`, `NOTICE`, and `CONVERSION-REPORT.txt`, and `make licenses` copies the first
  two into the app's licences.

### Numbers

- Asset: 7,909,067 bytes against the 8 MiB bound, 62,574 rules, converter version 2.
- Conversion: 81,995 filters read, about 80,560 converted, about 1,435 skipped, none with an exception whose effect
  could not be bounded. The skipped counts by reason are in `CONVERSION-REPORT.txt`.
- Compile call on the main thread, five samples in separate processes, macOS 26.7.3, debug build: minimum 87.4 ms,
  median 89.9 ms, maximum 93.4 ms, against a 100 ms budget. Wall time 1.79 to 1.87 s. Compiled store 27.6 MB.

The margin is thin. An ungated test holds the asset under 8,000,000 bytes and 63,000 rules, and says to rerun the
gated measurement before raising either.

Reproduce with `UNITERM_BROWSER_TAB_COST=1 make test-package-select PACKAGE_TESTS='BrowserBlockingCostTests'`.

### A correction to M1

M1 recorded that a rule never stops a page's own document request. The review of M2 showed that was false. A tab's
web view is built with the lists installed, so a rule with no resource type blocked the top document, on the first
load and on later ones. 52,138 of the starter's block rules carry no type. A real-tab test failed on the unfixed
code with no request reaching the server.

The fix makes the recorded behavior true for every source. When a list has a block rule, its compile text gains one
rule after the last block that exempts top-frame `document` and `popup` loads. Hiding rules from before that point
move after it, since an exemption at the end cancelled hiding. The stored source, its hash, and its counts are
unchanged, and each rule's original bytes are kept. Compiled identifiers gained a suffix, so no earlier copy is
reused. M1's As built bullet, M5, the Decision Log, and the user doc are corrected.

### Checks and scope

The scope widened from the plan's list. M2 edits `UITests/UnitermUITestCase.swift`, a shared UI helper, so the full
UI suite ran once, as the project's rule and the plan's worst case say.

- `make lint`, `make check`, `make licenses`, `make starter-list`: pass on the final tree.
- `make test-package`: pass, about 16 minutes, after the last source edit. A one-word comment edit followed.
- `make test-app`: 59 minutes, 8 failures in 162 tests, on the tree before the review fixes. See below.
- The three browser UI classes on the final tree: recorded under "UI classes on the final tree".

### Unowned failures in the full UI suite

The full suite failed these eight. Each class passed when rerun alone.

- `BrowserBlockingUITests.testAListImportedInTheManagerReachesAnOpenPaneOnItsNextLoadAndRemovalEndsIt`: no browser
  pane opened.
- `BrowserPageUITests.testACommandClickOnALinkOpensASelectedTabRightAfterItsOpener`: the Cmd-click opened no tab.
- `MarkerUITests.testTheBadgeMenuNamesItsControllerForReview`: the badge menu listed no controller.
- `MessageHistoryUITests.testTheLossStripCountsWhatAnInfoFloodDroppedInDark`: the shell never finished its notes.
- `PendingRequestsUITests.testAnOutsideProgramsFirstPaneOpensWithoutBringingUnitermForward`.
- `ScriptRunUITests.testAScriptCapturesItsTerminalInAMinimizedWindowAndAViewerIsRefused`: the review never reached
  the panel.
- `TabsUITests.testAHiddenTabsShellSeesTheWindowSize`: the hidden tab's shell kept 119 columns.
- `TerminalLinkUITests.testCommandClickOnARelativePathOpensNothingAndSaysWhy`: the message did not say why.

Evidence that M2 does not own them: seven are in classes M2 does not reach, every UI test launches with the starter
off, and each class passed alone. Another terminal app was frontmost at the start of at least one failing test. The
failures began in the suite's first minute and ran through it. Another session's `make ci-package` overlapped the
last 26 minutes.

What stays uncertain: no reproduction in the original order, and no run on the base commit. A passing rerun does not
prove a fix. The crash report folder was not read.

### Best guesses during M2

- **The top-frame exemption**, above. If wrong, a WebKit JSON author regains the power to block a whole page from
  loading as the top document, and the appended rule goes. A side effect: a `make-https` or other rule before the last
  block also loses to the exemption for top documents.
- **"Ad-only" is EasyList proper, adult ad files included.** Nothing from EasyPrivacy or the annoyance lists. A
  default install therefore carries rules that name adult sites. Dropping them means removing the five
  `easylist_adult` inputs from the pin. The reviewer left this to the user.
- **The starter cannot be removed or disabled.** The per-tab toggle is the way out. A stored "off" needs a catalog
  format change.
- **The starter counts toward the bounds**, and it activates when the catalog file is unreadable or from a newer build.
- **Blocks with no type carry no `resource-type`.** Writing every type out put the asset over 8 MiB. The exemption
  above is what keeps them off top documents.
- **A trailing `^`** yields a second rule that ends the address there. One request exception in the pinned inputs
  needed it, or its block stayed active.
- **The exception test routes real hosts to the fixture server through a test proxy**, since the asset has almost no
  host-free exceptions.
- **The pin holds a converter version constant**, not a revision. The starter-list decision is amended in place.

### Review findings

All fixed unless noted.

- Bare blocks matched top documents. CONFIRMED by a failing test, fixed as above.
- Three unrelated package tests compiled the real asset, since `live` defaulted the starter on.
- Nothing ungated guarded a pin bump against the budget.
- The starter-list decision still said "converter revision".
- The ADR-07 deviation quoted 70 ms and reasoned only about imports. It now gives the measured range and the
  every-clean-launch exposure, proven only on macOS 26.7.3 until M5. M5 gained a check for it.
- `ConnectRelay` listened on all interfaces. It binds to loopback.
- Input 25 of the pin is empty upstream at the pinned commit. It stays, with a comment, and the pin test asserts the
  exact input list.
- The adult ad inputs: disposition `user`. Not changed.
- Licence gaps the reviewer called non-blocking, not changed: the EasyList file headers' own copyright lines are not
  carried into the asset, and the asset has no notice beside it inside the bundle.
- A list that repeats the key `action` on a rule could misplace the exemption, since placement uses Foundation's
  reading. It does not change what WebKit blocks. Not filed.

ADR candidates checked against the bar: a numeric 100 ms main-thread budget is the proposal's figure, not ADR-08's.
It did not pass the bar here and is not recorded.

### Left for the user

- Whether a default install should carry the adult ad files.
- `.cg.yaml` has a one-line change this run did not make. It is not committed by this run.

### UI classes on the final tree

`make test-app-select UI_TESTS='BrowserBlockingUITests BrowserUITests BrowserPageUITests'` ran on the final tree,
after the review fixes: 31 tests, 0 failures, 193 seconds.

## M3: WebKit JSON subscriptions

Commit: "Subscribe to content blocking lists by address, and check them daily".

### What was built

- A subscription is a catalog entry of a new kind, `webkit-json-subscription`, at the same store version. It carries
  the accepted version, its address, its validators, and its retry state. An older build keeps the entry as bytes.
- The app's first network client, `URLSessionContentFetcher`. The session keeps no cookies, credentials, or cache.
  Redirects pass the address policy, at most five. The size cap counts decoded bytes while the body streams.
  Timeouts are 30 s idle and 120 s total. Nothing runs on the main thread.
- Storage gained `.subscribe`, `.replace` as a compare-and-swap on the accepted hash, `.note`, and a sweep. All run
  under the catalog's lock. Publication is one atomic write.
- A daily check on the injected clock and scheduler, one when due after launch, and one after wake. Checks run one at
  a time and never walk tabs. The attempt start is written before the fetch.
- The manager has a Subscribe button and a sheet for the address. A detail area shows the address, the last
  successful update, the current error, and the next check.

The opening proof passed: `URLSession` reaches a plain-http fixture on loopback, in the test process and in the app.

### Checks and scope

The plan's scope ran, with nothing widened. No shared UI helper changed.

- `make lint`, `make check`: pass.
- `make test-package`: pass, 919 s, after the last source edit.
- `make test-app-select UI_TESTS='BrowserBlockingUITests'`: 9 tests, 0 failures, on the final tree. The coordinator
  viewed the `subscribe-sheet`, `subscription-detail`, and `subscription-failed-update` captures.

No unowned failures.

### Main-thread cost by list shape

Review asked whether a fetched list could stall the main thread. The compile call was measured in a debug build on
macOS 26.7.3, five samples each. Cost is close to linear in rule count, and the slope depends on the shape.

| Shape | Rules | Compile call (ms) |
|-------|-------|-------------------|
| Plain | 100,000 | 76.6 to 77.4 |
| Plain | 150,000 | 114.1 to 116.7 |
| Host, third-party | 75,000 | 95.6 to 98.4 |
| Host, third-party | 150,000 | 191.9 to 193.2 |
| Three domain conditions | 50,000 | 98.8 to 105.5 |
| Three hiding selectors | 50,000 | 84.3 to 86.0 |
| Three hiding selectors | 75,000 | 127.6 to 131.8 |

The 100 ms point falls near 50,000 domain rules, 58,000 hiding rules, 78,000 host rules, and 130,000 plain rules. The
starter list has 62,574 real rules and takes about 90 ms. No bound on bytes, rules, or one rule kind keeps every
shape under 100 ms and still admits an EasyList-sized list. So no bound was built.

Reproduce with `UNITERM_BROWSER_TAB_COST=1 make test-package-select PACKAGE_TESTS='BrowserBlockingCostTests'`.

### Best guesses during M3

- **ADR-08 is recorded as a deviation.** A server that sends a valid list of a costly shape can stall the main thread
  for about 210 ms at worst, on the daily check, at launch, or after wake. The bounds are 150,000 rules and 8 MiB a
  list, one fetch at a time, and one compile a check. The options not taken are in the Decision Log. If wrong, fetched
  lists need a compile that does not run in the app's main thread, which WebKit's public API does not offer.
- **The fetch runs in the app, not in a helper.** A fetching helper needs network access, so it could not hold the
  plain App Sandbox, and the compile would still run in the app. The ADR-07 deviation says so and names the helper as
  the option not taken.
- **https only.** Loopback http works in debug builds, behind `UNITERM_BROWSER_SUBSCRIPTION_HTTP=loopback`, for tests.
- **A replacement needs room for the old version, the new one, and every unnamed file under 32 MiB.** A catalog near
  the bound cannot update and says so.
- **Retry state lives in the catalog entry.** A saved retry time is clamped to seven days, at load and at every
  scheduling pass.
- **A failed add leaves no row.** There is no Check Now command.
- **Source identity is the id plus the address as typed.** A redirect never changes it. A duplicate is refused.
- **The schedule runs from launch with no pane open**, only while a subscription exists.
- **Two running instances check on their own.** The loser of a compare-and-swap keeps its version until relaunch. One
  instance can cost the other a compiled copy, which the next launch rebuilds from the saved source.
- **An import's room check now counts unnamed files too.** This changes M1's behavior slightly.

### Review findings

All fixed unless noted.

- Temp files a killed write left were counted against the room and never swept. CONFIRMED by a failing test. The
  sweep now removes them.
- A clock set forward and then corrected could park a subscription until relaunch. Traced and confirmed by a failing
  test. The clamp runs at every scheduling pass, and the manager's rows follow it. The implementer first dropped the
  row assertion when it failed. The coordinator sent it back, and the row rebuild and the assertion are in.
- The ADR-07 entry for the fetch stated a choice, not why isolation was not possible. Reworded.
- The subscribe message rewrote "Imported" inside a list name. It is built from parts now.
- A doc line ran to 120 columns.
- ADR-13 does not apply, as the plan guessed: `adr-impact` read the ADR's text and agreed.

ADR candidate checked against the bar: a rule for the app's own unattended network requests. One client exists, so
it is not recorded.

### Left open

- The manager's Status column cuts off "Ready, update failed". The next milestone adds a longer status, so its brief
  carries the fix.

## M4: EasyList-style sources

Commit: "Convert EasyList-style lists in a sandboxed helper".

### What was built

- A sandboxed helper, `ListConverter`, converts filter text to WebKit rules. It holds the App Sandbox and nothing
  else. The app links no converter code. It reads a bounded prefix of the text to tell the format, and treats the
  helper's output as untrusted.
- An internal wire, `ListWire`, at version 1. Every length is checked before allocation.
- A supervisor per conversion: 60 s, 512 MiB, a liveness probe. A crash, a hang, or bad output fails that one
  conversion and leaves the catalog unchanged.
- Two new catalog entry kinds at the same store version, `easylist` and `easylist-subscription`. The catalog keeps
  the text, the rules, and a conversion report. All three count toward the 32 MiB total.
- The manager shows what a conversion left out, with counts and one example per reason.
- A converter bump reconverts each stored list once. The attempt is written first.
- The starter list was re-recorded with converter 3: 62,573 rules in 8,048,017 bytes.

### Checks and scope

Scope as planned: the whole package, the helper sandbox target, and `BrowserBlockingUITests`.

- `make lint`, `make check`, `make licenses`, `make starter-list`, `make test-helper-sandbox`: pass.
- `make test-package`: pass, after the last source edit. An earlier run of this milestone had 6,544 tests.
- `make test-app-select UI_TESTS='BrowserBlockingUITests'`: pass, 11 tests.
- The coordinator read both runs' records and viewed the manager captures. The Status column shows "Ready, update
  failed" whole.

### Numbers

- The starter list's compile call took 84.2 to 85.8 ms over six separate processes, median 84.9. None was a cold
  start. The only cold sample is 101.2 ms, on the earlier asset. The proposal says the list is not shown inside its
  own 100 ms budget on a cold start, and M5 carries that as a risk.
- The size tripwire is 8,050,000 bytes and 62,600 rules. About 2 KB of slack is left under it, and the catalog's
  per-list bound is 8 MiB.
- The helper converted a 2 MiB text in 0.97 s at a 58 MiB peak.

### Best guesses during M4

- **A page exception lifts only what EasyList says it lifts.** `$generichide` and `$elemhide` on a host lift hiding
  only. `$document` lifts blocks, on that host's pages only. If wrong, the exception emitters and the starter record
  change.
- **A hiding-only exception given by address is left out and counted.** So loopback and private-address pages keep
  generic hiding, where EasyList turns it off. WebKit cannot lift hiding by address without also lifting blocks. The
  other way repeats the address on every generic hiding rule, which took the asset to 9 to 11 MiB, past the 8 MiB
  bound. This one deserves the user's review.
- **A `$document` pattern must end at a host boundary or a path.** One that stops mid-host is refused as unbounded.
- **An exception whose narrowing cannot be stated is written without it**, when its own pattern bounds it. The
  report counts these. The list is rejected only when nothing bounds the effect.
- **Helper limits are 60 s and 512 MiB**, measured only through one gated test. The plan's figures were 30 s.
- **The catalog keeps both text and rules.** A report counts as a flat 64 KiB.
- **Format detection:** `[` followed by a letter is text, any other `[` is JSON. A subscription's text must show
  `[Adblock` or a `!` line in its first 64 lines.
- **One operation per source at a time.** A second check is refused. A reconversion waits.

### Review findings

First review:

- CONFIRMED by a real-WebKit test, fixed: hiding-only page exceptions lifted every block on any page whose address
  contained the pattern, such as `https://x.example/?r=http://localhost/`. A site could switch the blocker off for
  itself.
- Fixed, each with a test that failed first: a removal did not cancel a running conversion; an older build
  reconverted a newer build's output; a failed reconversion of an import recorded nothing and reran at every launch;
  report files were not counted in the room.
- Fixed: stale M2 figures in the proposal; the ADR-08 deviation quoted a 100 ms figure that ADR-08 does not hold.
- One trace did not confirm: a planted "attempt written, nothing else" state already waited out the day. The
  on-disk test pins the fix.

Recheck of the fixes:

- CONFIRMED by a real-WebKit test, fixed: WebKit keeps userinfo in the address it matches, so
  `http://<excepted host>:x@evil.example/` lifted every block. The pattern now ends at the real host and an optional
  port.
- CONFIRMED, fixed: a second operation on one source dropped the first one's cancel handle.
- Fixed: the Status column truncation the M3 capture showed, and "1 rules" in the detail text.

ADR check: no conflict and no new deviation. ADR-07 and ADR-08 stay recorded deviations. Two ADR candidates the
implementer named, a shared helper supervisor and the conversion model, do not meet the bar and are not recorded.

### Bugs found

- The converter's hiding grouping was quadratic in the selectors under one key. Fixed in the milestone's commit,
  since it sits in the same functions. A regression test pins it.

### Left open

- The implementer's first report said its declined command was a mistaken attempt to run its own driver script.
- No test-cost target was run.

## Run addendum, 2026-12-09

The user added three rows to this run while M4 was being built: `UTERM-059 M1`, `UTERM-058 M1-M3`, and
`UTERM-062 M1-M6`. `UTERM-068 M5` is held, since it needs a macOS 26.0 machine. The user approved a plan addendum for
the three rows. Each row gets its own report, which links here. The addendum's approaches, check scopes, and best
guesses are copied into those reports as each row starts.

The user also asked for `develop` to be rebased onto `upstream/main` when safe. That happens after M4 commits, before
the row review.

The user declined one command the M4 implementer sent for approval: a `python3` run of a path that climbed out of the
scratchpad to a file that does not exist. It followed a refused `bash -c` loop and reads as a probe of the permission
system. The coordinator told the implementer to stop probing and to measure the helper from a gated test.

A one-line `.cg.yaml` change that allows `swift run` came from this run's M2 implementer, as the user pointed out. It
is committed as "Let cg run swift run, for the starter list tool".

## Rebase and row review, 2026-12-09

### Rebase

`develop` was rebased onto `upstream/main` after the M4 commit, as the user asked. Four commits were already
upstream and dropped out. A fifth, "Make the directory check sharing test certain its callers have joined", became
empty and dropped too. Git reused recorded resolutions for two conflicts, in `spec/flaky-tests.md` and
`UITests/ControllerConsentUITests.swift`. A third, in `spec/flaky-tests.md`, kept both entries. One snip became
redundant and was dropped. The tree matched before and after that drop.

On the rebased tree, `make lint` and `make check` passed. `make test-package` ran 6,552 tests with one failure,
`ListConverterJobTests.testAHelperPastTheFootprintCapIsEnded`, which read a footprint of 0.

### Row review

Commit: "Keep a failed conversion's note, and an ended helper's footprint".

The review found nothing blocking. All four kinds of list go through one validate, compile, and publish path. The
user's two decisions hold. The ADR check found no conflict after the rebase.

- CONFIRMED by a test that failed first, fixed: a subscription check answered 304 cleared the note of a failed
  reconversion and its attempt time. The row read "Ready" while its rules still came from the old converter.
- Cause found, fixed: the failing footprint test exposed a product race. A tick after the cap had ended the helper
  read the dead helper's footprint as 0 and overwrote the recorded one. A new test forces that order and failed
  before the fix. `spec/flaky-tests.md` has the entry.
- Fixed: a milestone ID in a test comment; stale size and cost figures in three comments; `folder()` and `settle()`
  copied across seven test classes, now shared in `BrowserHarness.swift`; two doc statements.
- Proposal: the ADR-08 deviation now names the launch path. `prepare` compiles every saved source on the main actor
  when WebKit holds no compiled copy, up to 16 in a row, with no user waiting. Nothing mitigates it. This deserves
  the user's review.
- Best guess: on an unchanged answer with an old converter, the whole conversion record is kept, attempt time
  included. So the retry waits out its day.

Checks after the fixes: `make fmt`, `make lint`, `make check`, `proposals.py check`, and the full `make test-package`
passed. The harness change is in the package tests only, so no shared UI helper changed.

Freeze hunks with origin `other` exist in UTERM-003, UTERM-017, and UTERM-042. The run did not make them and did
not touch them.

The row is finished. It moved from `queue.md` to the end of `history.md`. The proposal stays `accepted`, since M5
waits for a macOS 26.0 machine. A snip commit follows the row.
