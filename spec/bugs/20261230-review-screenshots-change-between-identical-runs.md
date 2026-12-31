# Review screenshots change between two runs of the same uniterm

**Status:** open
**Validation:** measured on 2026-12-30, from two full retakes in the UI-test VM
**Purpose:** a retake should change only the pictures whose look changed, per "Take the review screenshots" in
`.claude/skills/hand-checks/SKILL.md`.
**Reach:** anyone who retakes the review screenshots with `/hand-checks`.
**Harm:** a real change is lost among about 100 false ones, and each retake adds pictures to git that show nothing new.

## Observed

100 of the 230 pictures that both runs took were not the same, pixel for pixel. The counts by group are in
[the report](../reports/20261230-review-screenshots-in-the-ui-test-vm.md).

## Cause

These were seen in the pictures. Only a sample was looked at.

| What changes | Example |
|---|---|
| The port of a test's local web server | `127.0.0.1:49244`, then `127.0.0.1:49242`, in `browser-pause-card` |
| IDs that are new on each launch | The Window row in `pane-inspector` |
| Random names a test gives its files | `6E3E69CE.sh` in `uterm-047-m1-script-labels-in-history` |
| Process IDs | `PID 3222` in `uterm-042-m1-badge-controller-items-look` |
| The text cursor, partway through its fade | The address field in `browser-blocking/subscribe-sheet` |
| Live map content | A landmark that had faded in only once, in `uterm-008-m2-pin-look-flavors` |
| The window behind uniterm | The VM's own Terminal, in `uterm-009-m2-nested-cell-popover` |
| A repeated prompt | See [20261230-a-narrowed-terminal-sometimes-repeats-its-prompt](20261230-a-narrowed-terminal-sometimes-repeats-its-prompt.md) |

## Repro

Run the tests of `browser-pause-card` twice. Collect the first run into a clone of the content folder, and commit it there.
Collect the second into the same clone. `collect-reviews.py` lists the pictures that changed. None should.

## Fix

Partly fixed by "Keep the login time out of the UI-test VM's terminals" and "Show one fixed folder in the waiting tab's
review screenshot".

- **Ports, names, and IDs:** give each review test fixed values where it can choose them. A window ID and a process ID come
  from uniterm and macOS, so those need a design call: a debug hook that shows a fixed value, or leaving them to differ.
- **The cursor:** hold it steady while a review picture is taken.
- **The window behind:** hide the VM's other apps before a review picture is taken.
- **Maps:** wait for the map to settle. Apple can still change its map, so a person should always look at these.

Do not skip pictures by a count of changed pixels. The cursor changed 128, and a real border could change as few.
