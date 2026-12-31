# A narrowed terminal sometimes repeats its prompt

**Status:** open
**Validation:** seen in screenshots. Not confirmed as uniterm's fault, and not reproduced by hand.
**Purpose:** libghostty erases a marked prompt when the terminal resizes, and expects the shell to draw it again, per the
`testAClickOnAPromptWritesNothingWhileInputIsOff` entry in `spec/flaky-tests.md`. So one prompt should remain.
**Reach:** unproven. UI tests meet it by dragging a window to its narrowest. A user who drags a window the same way may too.
**Harm:** unknown. The extra line looks wrong. Nothing seen suggests that typed text or output is lost.

## Observed

After a window is dragged to its narrowest, the terminal sometimes shows a leftover piece of its prompt above the real one:

```
Machine ~ % admin@Manag
admin@Manageds-Virtual-
Machine ~ %
```

Without the fault, only the last two lines show. The prompt is zsh's default, and wraps at that width.

Two runs of the same uniterm in the UI-test VM, on 2026-12-30, differed this way in six pictures:

| Review | Run 1 | Run 2 |
|---|---|---|
| `uterm-017-m1-window-slots-narrow`, four pictures | One prompt | Repeated |
| `uterm-043-m1-suspended-driver-look`, two pictures | Repeated | One prompt |

Three of the six were looked at by eye. The others differ by the same number of pixels in the same size of box.

## Repro

Not reliable yet. Run `WindowSlotUITests` and `ExecPaneUITests` in the VM several times, and compare the pictures whose names
hold `narrow`. To tell uniterm from the shell, drag a stock terminal with the same prompt the same way.

## Fix

None proposed, since the cause is not known. First find out whether the drag sends the shell several sizes, and whether zsh
draws its prompt for one of them after libghostty has already erased the old one.
