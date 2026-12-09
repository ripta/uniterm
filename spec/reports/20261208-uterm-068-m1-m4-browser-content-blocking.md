# UTERM-068 M1-M4: browser content blocking

The only row of the `/work-queue` run of 2026-12-08, started with no arguments.

## Run state

The row starts after the commit "End a crashed app's exec programs, and wake its stopped sessions". A snip commit
sits on top of it and is the run's base.

| Milestone | Run status |
|-----------|------------|
| UTERM-068 M1 | DONE |
| UTERM-068 M2 | IN PROGRESS |
| UTERM-068 M3 | QUEUED |
| UTERM-068 M4 | QUEUED |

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
