# Can review screenshots be retaken and compared automatically?

<!-- session-report owner: 244171e9-d5fb-44be-acd1-25a22887557f -->

**Date:** 2026-12-30

The hand-checks site shows testers screenshots that uniterm's UI tests take. A "review" is one such set, which a person
judges by eye. The plan was to retake every review in the UI-test VM, compare each picture with the kept one, and commit
only those that changed.

**Answer:** not yet. The VM takes them well and shows none of the user's names. But with the same uniterm, 100 of 230
pictures differed between two runs. Three tests also fail every time all the reviews run together. Final screenshots
should wait until the code they show is on `main`.

| Finding | State |
|---|---|
| The VM keeps the user's account and machine names out of the pictures | Confirmed |
| The full-screen test makes the next three tests fail | Trigger confirmed, mechanism not known |
| Pictures change between identical runs | Confirmed, causes known for a sample |
| A narrowed terminal sometimes repeats its prompt | Seen, cause not known |
| Screenshots taken before landing go out of date | Follows from how they are stamped |

## Setup

- The Tart VM `uniterm-ui`, on macOS 26.6.2. Its account and machine read `admin@Manageds-Virtual-Machine`.
- uniterm at "Show one fixed folder in the waiting tab's review screenshot", on local `main`. Nothing was pushed.
- Two full retakes, one after the other, of the 107 tests behind the 65 reviews. Each used
  `UI_TEST_RUNNER=vm make test-app-select UI_TESTS='<the tests>'`. The first took 20 minutes of test time.
- The test names came from the `test` field of each `reviews/<id>/manifest.json` in the content folder,
  `~/projects/uniterm-hand-checks-content`.
- `.claude/skills/hand-checks/assets/collect-reviews.py` compared the pictures. Two match only when their size, color
  profile, and every pixel are the same.

## The VM keeps names out

The text in all 240 kept screenshots was read with macOS's text recognition. It found no account name, full name, or host
name of the user's Mac. Every full prompt and home path was the VM's. Text cut short in a picture could still escape that
check, so `collect-reviews.py` also refuses a result whose recorded Mac model is not a virtual machine.

## The full-screen test breaks the tests after it

| Run | Full-screen test | Next three tests |
|---|---|---|
| Full retake 1 | Passed | All failed |
| Full retake 2 | Passed | All failed |
| The three alone | Not run | All passed |
| Full-screen test, then the three | Passed | All failed |

The full-screen test is `PaneInspectorUITests/testThePanelShowsOverAFullScreenWindow`. It ends while uniterm still fills
the screen. In the next three launches, uniterm receives keys at first and then stops. The tests after those three passed.
The evidence, and the fix to try, are in
[20261230-a-full-screen-test-makes-the-next-ui-tests-lose-keys](../bugs/20261230-a-full-screen-test-makes-the-next-ui-tests-lose-keys.md).

## Pictures change when uniterm does not

230 pictures were taken by both runs. 130 matched exactly, and 100 did not. The 100 fall into these groups:

| Differing pictures | Group | Cause |
|---|---|---|
| 25 | Map viewer | Live Apple Maps. In the one compared by eye, landmark labels faded in at different times |
| 10 | Pane inspector | In the one compared by eye, a window ID that is new on each launch |
| 6 | Narrow terminals | A repeated prompt, in one run of the two. See below |
| 4 | A 4 by 32 pixel box | The text cursor, caught partway through its fade |
| 55 | Everything else | Mixed. The ones looked at showed random ports, random script names, process IDs, and the VM's own Terminal window behind uniterm |

Only a sample was looked at, so the last group may hold causes not named here. Two causes were fixed before these runs: the
`Last login` line, and a random folder name in the waiting tab. The rest are in
[20261230-review-screenshots-change-between-identical-runs](../bugs/20261230-review-screenshots-change-between-identical-runs.md).

A count of changed pixels cannot tell noise from a real change. A cursor changed 128 pixels, and a real one-pixel border
could change as few.

## A narrowed terminal sometimes repeats its prompt

Six pictures of a window dragged to its narrowest differ by one extra prompt, `Machine ~ % admin@Manag`. It showed in the
first run for one test and in the second run for another. This may be uniterm or the shell. See
[20261230-a-narrowed-terminal-sometimes-repeats-its-prompt](../bugs/20261230-a-narrowed-terminal-sometimes-repeats-its-prompt.md).

## When to take the final screenshots

Take them once the code is on `main`, from the same commit as the build that is published.

- Work that lands later can change the look. On 2026-12-30, `origin/develop` held "Move the data viewer's filter to its own
  line in a narrow pane", which `main` did not.
- Each review records its commit. Landing rewrites commits, so a commit recorded before landing may never be on `main`.

The kept screenshots were taken on 2026-12-23, and are already out of date. 181 of the 230 that retake 1 took differ from
them. Some of that is noise. Some is real: terminal text moved right to make room for "Show each command's result beside
its rows in a terminal".

`UITests` also takes screenshots for `uterm-085-m6-command-results-look`, which has no check in the content folder yet.

## Next steps

1. Make the full-screen test leave full screen, and run the four tests in order again.
2. Remove the noise from ports, IDs, names, and the cursor. Retake twice, and count again.
3. Find what repeats the prompt.
4. Once the code is on `main`, retake the reviews and publish them with a build of the same commit. The collector could
   refuse a commit that is not on `origin/main`. That rule is not built.

Maps may never match exactly. A person should look at those each time.

## Status

- Analysis only for the three bugs. None is fixed.
- Landed on local `main`: "Keep the login time out of the UI-test VM's terminals" and "Show one fixed folder in the waiting
  tab's review screenshot".
- No screenshot from these runs was committed. The content folder still holds the ones from 2026-12-23.
- The full logs were in a temporary folder and are not kept. The lines that matter are in the bug files.
