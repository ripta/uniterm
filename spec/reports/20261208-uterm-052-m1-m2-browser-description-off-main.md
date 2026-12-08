# UTERM-052 M1-M2: browser description off the main thread

Second row of the `/work-queue next 3` run of 2026-12-08. The run's state, its owed UI and package runs, and its
planning notes are in `20261208-uterm-029-m1-m3-presentation-extras.md`.

The row starts after the commit "Share one terminal-text filter, and finish the presentation extras".

## Best guesses from the plan

- M2's map check drops "a clean pane holding command layers". The commit "Let a program's pin commands edit the map's
  document" removed command layers. The check covers a dirty pane and a clean pane.
- The risk text on a commit is corrected. `didCommit` reports the change at once. The test for a commit with no later
  title event stays.

## Findings before M1 started

A planner read the code for M1 and found three of its checks rest on stale facts.

- The pane close no longer encodes history. The fix for the bug
  `20261122-browser-close-encodes-every-tab-history-on-main-thread` made the undo state hold its value unconverted.
  A close now reads each loaded tab's history and converts nothing. The proposal still says it "reads and encodes".
- 10,000 loaded tabs cannot exist in one test. A loaded tab needs a live web view. The measurement uses 8 real
  loaded tabs for the cost of one read, and restored tabs that hold a history record for the rest.
- The pass over kept encoded records does not exist until M2. M1 times a stand-in of the same shape, and M2 times
  the real call.

M1 amends those checks as corrections of fact, each a run best guess.

## M1: Measure the full description

Commit: "Measure what the browser's description costs at 1,000 to 50,000 tabs".

Only a test file and the proposal changed. The tests print milliseconds and assert counts, never times. All five
skip unless `UNITERM_BROWSER_DESCRIBE_COST` is set, so they add no time to a package run. Reproduce with
`UNITERM_BROWSER_DESCRIBE_COST=1 make test-package-select PACKAGE_TESTS='BrowserDescribeScaleTests'`.

### Numbers

Debug build, 2026-12-08, records of a 50-byte URL and a 25-character title. A time is the fastest of 5 runs unless
noted. This run overlapped a full package run, so its times run about 10% high.

| Row | 1,000 tabs | 10,000 tabs | 50,000 tabs |
| --- | --- | --- | --- |
| Full `describe()` | 20.3 ms | 206.9 ms | 965.0 ms |
| Record encode alone | 19.8 ms | 203.8 ms | 1,017.0 ms |
| Stand-in pass over kept records | | | 3.2 ms |
| Quiet close, a cache hit | 21.6 ms | 209.9 ms | |
| Cold close, no WebKit reads, 3 samples | 21.4 to 21.9 ms | 205.3 to 214.2 ms | |

- A full `describe()` is the record encode and almost nothing more, about 20 microseconds a tab.
- The stand-in pass is about 300 times cheaper than the encode at 50,000 tabs. M2 times the real call.
- The undo part's build is the cold close minus the encode. At 10,000 tabs the three samples span -7.9 to 0.9 ms.
  That is inside the encode's own spread, so the build is not told apart from zero.
- A first WebKit history read took 0.011 to 0.030 ms a tab on 8 real loaded tabs. A repeat read took 0.012 ms. A
  first describe minus a second gave 0.212 ms a tab, one sample, which includes first-use costs. About 150 ms at
  10,000 loaded tabs is extrapolated from 8 tabs.

### Checks

- `make fmt-check`, `make lint`, `make check`: pass.
- `BrowserDescribeScaleTests` and `BrowserDescribeCostTests`: pass without the gate, 5 skipped, and with it, 0 skipped.
  The coordinator reran the ungated command.
- The real-loaded-tabs test drives WebKit and ran while the screen was locked.
- `proposals.py check`: UTERM-052's new Pending override is reported as unanswered. That is expected.
- No reach check ran. The change adds one gated test file and touches no source.

### Best guesses

- M1's third check now names restored tabs holding a history record, with the read cost from 8 real loaded tabs.
- M1's second check now says the pass is timed through a stand-in until M2 builds it.
- The Summary no longer says a close encodes history.

### For the user: a Pending override on the save decision

The user chose on 2026-11-22 to pay the history cost at a pane close. That decision's text says a close "reads and
encodes" each loaded tab's history. Since the 2026-11-23 fix a close reads and converts nothing. The run did not
reword the user's decision. A `**Pending override:**` line under it gives the corrected wording. The choice itself
stands, and the cost it accepted went down.

### Review

The ADR check found no conflict. It noted that 908 ms on the main thread is not a bounded wait under ADR-08, so M2
must name its bound, and that a pane close still reads every loaded tab's history on the main thread.

- Fixed: the "quiet close, undo part" row measured a cache hit and was explained as noise.
- Fixed: the two WebKit read figures were joined by "the truth lies between". Each is now labelled for what it is,
  and a first-read figure was added.
- Fixed: four of the five tests ran on every package run and asserted no time. All are gated now.
- Fixed: the implementer had reworded the user's decision. Those hunks are reverted, as above.
- Kept: the `(work-queue, best guess)` tag, so an entry is not read as the user's.
