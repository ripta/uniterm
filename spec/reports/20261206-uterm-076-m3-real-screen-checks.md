# UTERM-076 M3 real-screen menu bar checks

<!-- session-report owner: 57e28f08-52e3-47e1-a3ad-8cb8b8c1b516 -->

This is the first row of a `/work-queue next 3` run started on 2026-12-06 on branch `agent/petunia`. It also carries
the run state.

## Run state

- Run base: the commit "8< --- snip ---" that sat at the tip of `agent/petunia` when the run started. Every row
  starts from the tip left by the row before it.
- Specs live in the code repo, so the specs commits are the code commits.
- The run is serial. No row runs in a worktree.

| Row | Milestone | Status |
| --- | --- | --- |
| UTERM-076 M3 | M3 Real-screen checks left to the user | DONE |
| UTERM-040 M1-M3 | M1 One edit model for every source | DONE |
| UTERM-040 M1-M3 | M2 Edit commands | DONE |
| UTERM-040 M1-M3 | M3 The listing | DONE |
| UTERM-039 M1 | M1 Drop the cap | DONE |
| UTERM-033 M1 | M1 Adopt a restored group | DONE |
| UTERM-048 M1 | M1 The shared snapshot | DONE |

Rows added on 2026-12-06 at the user's request: UTERM-033 M1 and UTERM-048 M1, the next two rows in the queue. Both
proposals are accepted, with no dependencies, and `proposals.py row` reports both ready. The run stays serial.

Snip markers, at the user's request: one before UTERM-039 M1 and one after it. UTERM-039 lands alone, and UTERM-033 and
UTERM-048 land as one batch.

The user's answer for UTERM-033, on 2026-12-06: the Allow row says, for each member whose body passes keys to
controller commands, that its keys reach that controller. The risk "In-flight proposals widen what Allow turns on"
asked UTERM-024 to state how an adopted group's members take part, and UTERM-024 shipped without it. This meets the risk
as written. M1 gains a check for it.

Skipped by `proposals.py next`: UTERM-029 M1-M3, because UTERM-026 has no queue row for its unfinished milestones.

Later row reports:

- `20261206-uterm-040-m1-m3-program-pins-edit-the-map.md`
- `20261206-uterm-039-m1-controller-tabs-uncapped.md`
- `20261206-uterm-033-m1-reclaim-restored-group.md`
- `20261206-uterm-048-m1-shared-pane-snapshot.md`

### CI waiting evidence

`make ci-waiting-evidence` ran once while planning, on 2026-12-06, with the sandbox off.

- Failures of the remapped shortcut test since 2026-11-26T04:23:45Z: WAITING, none. Run 46577169731 attempt 1, app (2)
  was already read.
- App jobs whose test step reached its 38-minute limit: WAITING, none.
- Pull request runs toward a second first-try measurement: WAITING, 14 of 50.
- GitHub would not serve the logs of 23 jobs, so the command could not judge them. They bear only on UTERM-060 M5's
  trigger, which is not in this run. They were not read by hand. The next UTERM-060 run should look again:
  - run 47505333443 attempt 1, app (0)
  - run 47503605434 attempt 1, app (0)
  - run 47417494696 attempt 1, app (2) and app (1)
  - run 47406798498 attempt 1 and attempt 2, app (0)
  - run 47373524856 attempt 1, app (1) and app (0)
  - run 47366038227 attempt 1, app (2) and app (1); attempt 2, app (0) and app (1); attempt 3, app (0)
  - run 46709053149 attempt 1, app (0), app (1), and app (2)
  - run 46676665037 attempt 1, app (1) and app (2); attempt 2, app (2)
  - run 46672519938 attempt 2 and attempt 4, app (0)
  - run 46060052567 attempt 1, app (2) and app (1)

None of the run's rows waits on CI, so nothing was held.

### Plan best guesses for the whole run

1. UTERM-076 M3 is marked DONE with the notch check recorded from a UI test and the other checks left to the user.
   This follows the UTERM-061 M2 precedent, where a milestone of user checks is DONE and its As built lists what still
   waits for the user.
2. UTERM-040 M2's new command names are `add-pin`, `remove-pin`, `clear-pins`, and `set-pins`. The old names `add`,
   `remove`, `clear`, and `set-layer` are refused by name. The proposal leaves the names to M2.
3. A retired-name table on the applet command schema, checked by the dispatcher before its unknown-command reply.
4. The failed-read state refuses a program's edit with the existing `failed` code.
5. A map command names no tab yet. The map publishes one fixed tab until UTERM-062 M5.
6. UTERM-040 M1's burst measurement decides what follows. Under 30 ms closes the deferral. Over 30 ms with one patch
   under bounds the map's edits per main-thread turn. Over 30 ms for one patch lowers the byte bound or amends the
   check.
7. The map's byte bound is set from M1's measurement on this machine, an Apple M3 Max.
8. UTERM-039 also drops the cap sentence in `docs/scripting.md`.

## M3: Real-screen checks left to the user

### Machine

- `system_profiler SPDisplaysDataType`, run outside the sandbox: one display, "Built-in Liquid Retina XDR Display",
  3456 x 2234 Retina, main, online. That is the 16-inch panel, which has a notch.
- `defaults read -g AppleInterfaceStyle`: the key does not exist, so the appearance is Light.
  `AppleInterfaceStyleSwitchesAutomatically` does not exist either, so it is not Auto.

### Step 1, the notch

The coordinator ran:

```
caffeinate -dimsu make test-app-select UI_TESTS='MenuBarUITests/testAnIconMacOSHidesPostsAStatusLineNamingTheController'
```

It passed in 8.2 seconds of test time. The coordinator exported its two attachments with
`xcrun xcresulttool export attachments` and viewed them.

- `crowded-light-bar`: the right half of the bar holds the filler item and the system items. No red hammer shows.
- `crowded-light`: the full screen. No red hammer shows on the bar. The terminal pane's status bar reads "uniterm:
  macOS hid the menu bar icon of Synthetic Menu Icon, declared file ... (PID ...)".
- The test asserts the icon's frame starts left of 0. On this notched display, a crowded bar moved the icon off every
  screen, not behind the notch.

Not seen here: an icon that macOS leaves at an on-screen position behind the notch. That case stays with the user.

### Steps 2 to 5

They need the "Allow in the Menu Bar" switch, the System Settings list, or the dark appearance with two wallpapers. No
test may change those, so they are left to the user. The proposal's M3 As built lists each one with its command.

### Commits

- "Record the menu bar's notch check and leave the rest to the user"

### Check scope

`proposals.py check` and `freeze`, plus the one UI test above, run by the coordinator. No code changed, so no package
test ran.

### Review

- adr-impact: consistent with ADR-14. No conflict, deviation, or uncovered decision.
- Reviewer, four minor findings, all fixed:
  1. The light-appearance claim now cites M1's and M2's As built and the `defaults` reads. Fixed.
  2. "macOS moves the icon off screen" was general. It is now scoped to this run. Fixed.
  3. Two left-to-user checks began "With the example's icon up" without saying how. Each now carries its own steps.
     Fixed.
  4. Long chained sentences were split. Fixed.
- `proposals.py freeze` printed two hunks in UTERM-017 with origin `other`: an "Amended 2026-12-06" line under a
  settled decision, and a 2026-12-06 Decision Log entry about an in-pane banner for a refused drop. Another session
  made them. This run did not touch them. They are left for the user.

## Row review

- adr-impact on the row's range: consistent with ADR-09, ADR-12, and ADR-17. No conflict or uncovered decision.
- Reviewer: one low finding. Three Risks lines read as if M3 ran the dark bar, wallpaper, settings switch, and
  settings name checks. They now say the user runs them, and point to M3's As built, with a 2026-12-06 Decision Log
  entry. Fixed in "Say the user runs the menu bar's remaining risk checks".
- The proposal is now `implemented`, the index says so, and the row moved to `history.md`, in "Mark UTERM-076
  implemented and move its row to history".

## Final review

The final review covered the whole run, from the run base to "Click through a light app in the menu bar test, not
Finder".

- adr-impact: no conflict with an accepted ADR, and no deviation, supersession, or uncovered decision across rows.
  ADVISORY under ADR-18, which is proposed: UTERM-033 drops a group record it cannot read. The proposal records it.
- Reviewer: no blocking findings. Index, queue, and history agree with every proposal status, and the freeze check
  flags only UTERM-017's hunks from another session. Five minor findings, fixed in "Tidy what the run's final review
  found":
  1. `addPin` had a dead final branch. It is now one switch.
  2. adopt-group's Janet docstring left out `:window-id`. Added.
  3. UTERM-063 still named the retired command-pin snapshot in two lines. Each now carries a "Superseded in part by
     UTERM-040" marker.
  4. The scripting guide said a map with no file captures "the program's own pins". It now says the pins the pane
     holds.
  5. The scripting guide has no section on the map's commands. It had none before the run either, so no section was
     added. Left for the user.
- Full `make test-package`: passed after the fixes.
- Full `make test-app`: 189 of 190 passed. `MenuBarUITests.testChoosingARowWorksFromAnotherAppAndBringsNothingForward`
  hung past its one-minute allowance.

### The menu bar flake

The user asked that flakes found here be fixed when the fix is easy.

1. The first diagnosis blamed outside input. The input log saw modifier presses from outside the test runner, but not
   which key. "Record which modifier a stray key press was, to explain menu bar flakes" added the key code and flags
   to those lines, and a line each time the app becomes active.
2. The next run, with the tracing, showed a person's Command presses and mouse moves during its two failures.
3. A rerun on a quiet machine still hung, with no outside input. Its step log named the real cause. Each click
   through Finder resolved Finder about five times, and each resolution took 3.5 to 10 s, because XCUITest
   snapshots Finder's whole accessibility tree, desktop included.
4. "Click through a light app in the menu bar test, not Finder" clicks through Calculator, anchored on its window. The
   test now takes about 20 s. `MenuBarUITests` passed 10 of 10 on screen.

The tracing commit's body says the trace showed a person's input as the cause. That was true of one run but not the
root cause. `spec/flaky-tests.md` records the correction.

## Status

M3 is DONE and UTERM-076 is implemented. The notch check for an icon that stays on screen behind the notch, the
"Allow in the Menu Bar" switch, the settings list's name, and the dark-appearance captures wait for the user. The
hand-check bundle harvests them from M3's As built.
