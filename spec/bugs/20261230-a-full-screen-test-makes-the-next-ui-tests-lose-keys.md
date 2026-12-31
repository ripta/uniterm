# A full-screen UI test makes the next UI tests lose their keys

**Status:** open
**Validation:** reproduced in 3 of 3 runs with the full-screen test first. The three tests passed in the 1 run without it.
**Purpose:** a UI test's result should depend on uniterm, not on the test before it, per "Failures" in the coding
standards' `practices/testing.md`.
**Reach:** anyone who runs these classes together in the UI-test VM, such as to retake the review screenshots. CI's shards
were not checked.
**Harm:** three tests fail with nothing wrong in what they test, and their review screenshots are not taken.

## Observed

`PaneInspectorUITests/testThePanelShowsOverAFullScreenWindow` passes. The next three tests then fail:

| Test | Failure |
|---|---|
| `PaneTreeUITests/testASplitThatDoesNotFitIsRefusedWithAMessage` | The "not enough room" message never came after Cmd-D |
| `PaneTreeUITests/testSplitsNestAndEachPaneRunsAShell` | "Settings never opened" after Cmd-comma |
| `PendingRequestsUITests/testTheExternalSheetsAndBadgeForReview` | "the window never showed the request" after a typed command |

The tests after those three pass.

## Cause

The trigger is confirmed. The mechanism is not.

- The full-screen test clicks the window's full-screen button, takes its screenshot, and ends. It never leaves full screen,
  so uniterm is terminated while it fills the screen.
- Each later test launches a new uniterm, which receives keys at first. Then the keys stop, partway through. In the third
  test they stopped in the middle of a typed word.
- The `input-recording` lines show no key dequeued after that point. The log holds no quarantine line for those processes.
  uniterm's window was still key.
- `testmanagerd` still logged most of the lost keys as "confirmed by AX Notification". Its notifications at that point came
  mostly from `ThemeWidgetControlViewService`, an AppKit helper, and not from uniterm. That does not prove the keys went to
  the helper.

From the first full run, on 2026-12-31 in UTC:

```
05:18:20.870 Test end: -[PaneInspectorUITests testThePanelShowsOverAFullScreenWindow]
05:18:21.996 uniterm[4190] type=keyDown key_window=1477 key_code=36        (Return, the last key press received)
05:18:27.548 Issue in -[PaneTreeUITests testASplitThatDoesNotFitIsRefusedWithAMessage]
05:18:35.168 Event 24395: confirmed implicitly by confirmation delay timeout of 5.00s
05:18:43.778 uniterm[4264] type=keyDown key_window=1511 key_code=15        (r, partway through a typed command)
05:18:48.839 Event 24437: confirmed implicitly by confirmation delay timeout of 5.00s
```

`ShortcutOwnershipUITests` in `spec/flaky-tests.md` has the same symptom, with notifications from a process it could not
name. Whether a full-screen test ran before it was not checked.

## Repro

```sh
UI_TEST_RUNNER=vm make test-app-select UI_TESTS='PaneInspectorUITests/testThePanelShowsOverAFullScreenWindow PaneTreeUITests/testASplitThatDoesNotFitIsRefusedWithAMessage PaneTreeUITests/testSplitsNestAndEachPaneRunsAShell PendingRequestsUITests/testTheExternalSheetsAndBadgeForReview'
```

- Expected: all four pass.
- Actual: the first passes and the other three fail. Without the first, the three pass.

## Fix

Make the full-screen test leave full screen, and wait for the window to return to its old size, before it ends. Then run the
command above. This is untested. If the three still fail, leaving full screen is not enough, and the cause is elsewhere.

Look for other tests that end in full screen, and give them the same ending.

## Workarounds

Run the three tests in a separate `make test-app-select`.
