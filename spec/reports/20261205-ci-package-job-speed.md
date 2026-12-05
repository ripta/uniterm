# CI package job speed

<!-- session-report owner: land-branch run for agent/petunia, 2026-12-05 -->

This report records what was measured while trying to shorten CI, and why each attempt was kept or dropped. The
repo is public, so GitHub's standard runners cost nothing. Speed is the only reason to change them. The budget for a
paid option is at most $50 a month.

## Where the minutes went

From GitHub's job records for every workflow run created from 2026-12-03 00:00 UTC to about 02:30 UTC on 2026-12-05.
That is 38 runs and 57 attempts, most of them from one landing run. Each job is counted once, rounded up to the
minute. A rerun with `--failed` lists the jobs it carries over again, so a count that does not remove them is too
high by about a quarter.

| Job | Jobs | macOS minutes | Average |
| --- | --- | --- | --- |
| `app`, three shards a run | 104 | 1,867 | 17.9 |
| `package` | 41 | 1,199 | 29.2 |
| `ghostty-offline` | 39 | 183 | 4.7 |
| `swiftpm` | 37 | 36 | 1.0 |
| Total | | 3,421 | |

Linux jobs used 95 minutes.

| Where | macOS minutes | Share |
| --- | --- | --- |
| First attempts that passed | 1,739 | 51% |
| First attempts that failed, flakes and real failures | 641 | 19% |
| Reruns that did not end cancelled | 624 | 18% |
| Jobs that ended cancelled | 417 | 12% |

At the paid hosted rates found on 2026-12-04, these minutes would have cost about $205 at $0.06 a minute and about
$275 at $0.08. A full run used about 89 macOS minutes, or $5 to $7. Hosted runners are out of budget.

The workflow already cancels a superseded run. Its `concurrency` group sets `cancel-in-progress: true`. The 29
cancelled macOS jobs had spent about 380 minutes. Cancelling them saved about 195 more, the remainder of each job at
its average length.

Failures and reruns took about 37% of the minutes, the largest share that a change could recover. `CLAUDE.md` now
asks for a flake to be fixed, or traced until it can be, when CI sees it.

## Package tests in parallel

`swift test --parallel` runs each test in its own `xctest` process.

- Locally, with 3 workers on 14 cores: two full runs of 4,903 tests passed in 599 s and 579 s. A serial run takes
  about 20 minutes.
- Parallel runs first needed three fixes, landed in #178. Test pasteboards got UUID names, a check refuses the old
  naming, and the inspector connect-failure test was fixed. `NSPasteboard.withUniqueName()` repeated names across
  processes started at the same moment. A probe saw 4 repeats in 600.
- On CI, #179 ran the package tests with 3 workers on the 3-core `macos-26` runner. The job ran from 03:45:29 to
  04:15:59 UTC, 30.5 minutes. The build finished at 03:52:47, so the tests took about 23 minutes. That is no faster
  than serial.
- 17 browser and inspector tests failed on that run, by timeout and `InvalidTransition` errors. They pass serially
  and in local parallel runs. Three WebKit processes on three cores overloaded the runner.

#179 was closed. The fixes from #178 stay, so local parallel runs still work.

## Package tests in two jobs

#181 split the package tests by test target into two serial jobs. Half 0 ran the browser, inspector, exec driver,
and terminal surface targets, plus the other checks. Half 1 ran every other target. The split came from one passing
serial CI run, whose test cases summed to 1,278 s.

| Job | Run | Duration |
| --- | --- | --- |
| One package job | #180 | 23.3 min, 04:16:49 to 04:40:07 |
| `package (0)`, with the checks | #181 | 20.8 min, 04:48:07 to 05:08:53 |
| `package (1)` | #181 | 14.9 min, 04:48:08 to 05:03:02 |
| `app (0)`, `app (1)`, `app (2)` | #181 | 20.4, 21.3, and 15.4 min |

Locally, half 0 ran 1,021 tests in 324.6 s, and half 1 ran 3,941 tests plus the 2 log store tests in 361.3 s.

The longest package job dropped by 2.5 minutes. A run still waits about 21 minutes for its slowest UI shard. Even
balanced halves, at about 18 minutes each, sit under the UI shards. The extra job also counts against GitHub's 5
concurrent macOS jobs, and runners were queueing that afternoon. #181 was closed.

Two passing package jobs on 2026-12-04, before #178 landed, took 31.3 and 31.6 minutes. #180's took 23.3. Why it
dropped is not traced.

## Builds and caches

From the logs of 40 recent `app` shard jobs:

- Setup before the build took 0.6 minutes on average.
- `xcodebuild build-for-testing` took 3.4 minutes on average, 1.7 at least and 4.4 at most.
- A shard took 18.3 minutes on average.

Building once and passing the products to the three shards as an artifact would save about 7 runner minutes a run,
less the upload and three downloads, which were not measured. The shards would wait for the build job, and that job
would be one more macOS job under the 5-job cap. So a run would likely end no sooner.

The package job's `swift build` took 4.2 to 4.9 minutes before any test, in two logs. The pinned Ghostty build and
the SwiftPM checkouts are already cached. Neither job caches its own compiled products. A trial that caches `.build`
and `DerivedData` would show what they save. A fresh checkout gives every file a new modification time, which may
make our own modules rebuild anyway. Third-party packages would still be reused. Xcode 26 may offer a compilation
cache that survives fresh checkouts. Nobody has checked that yet.

## What stays open

- The UI shards are the longest jobs, at about 15 to 21 minutes. Splitting them further would add a 3.4-minute build
  to each new shard.
- Flakes cost the most. Each `app` rerun costs about 18 runner minutes and a wait for a free runner.
- A self-hosted Mac would fit the budget. GitHub had not started its announced $0.002 a minute fee for self-hosted
  runners as of late 2026. On a public repo, outside pull requests would run on that machine, so approval for outside
  contributors' workflows must stay on. UI tests need a logged-in desktop that nothing else uses.
