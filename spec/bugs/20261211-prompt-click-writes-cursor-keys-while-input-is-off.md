# A click on a shell prompt may write cursor keys while the terminal's input is off

**Status:** open
**Estimate:** medium; needs design. Two decisions are non-trivial: how far the no-write flag reaches, and how the flag
crosses the C interface. The 2026-12-12 sweep's triage judged every decision trivial, and its critic disputed that. See
"Sweep critique".
**Observed:** 2026-12-11, while fixing the scroll that wrote cursor keys with input off

## Observed

`acceptsInput` in `Packages/UnitermKit/Sources/TerminalSurface/GhosttySurfaceView.swift` says: "While false, nothing
reaches the child." `mouseDown(with:)` and `mouseUp(with:)` pass a left click to `ghostty_surface_mouse_button` when
`mouseMayReach` is true. With input off, that is whenever the child has not asked to hear the mouse.

In libghostty at the pinned commit, a left release calls `maybePromptClick` in `src/Surface.zig`. It writes to the pty
when all of these hold:

- The active screen's `semantic_prompt.click` is not `.none`. A program sets it with OSC 133 prompt marks.
- `cursor-click-to-move` is on. Its default is on in `src/config/Config.zig`, and uniterm's generated config does not
  turn it off.
- The cursor is at a prompt, the click was not a drag, and nothing is selected.
- The click is at or after the prompt.

It then writes a click event, `ESC [ < 0 ; x ; y M`, or one `ESC [ D` or `ESC [ C` per cell to move. None of this
needs mouse reporting, so `mouseMayReach` lets the click through.

Only the REPL turns input off today, while its helper is suspended. The REPL's own prompt sets no OSC 133 click
mode, as far as this trace went. Code the REPL runs could print the marks. A click on the suspended pane would then
queue bytes that the helper reads when it continues.

## Fix

The decision is how a click selects text and writes nothing. Options:

- Extend the libghostty patch `007-scroll-without-writing.patch` with a way to say a button event may not write,
  and skip `maybePromptClick` under it. The button call takes `ghostty_input_mods_e`, which has no spare meaning
  for this, so it needs a new call or a surface-level flag. A surface-level "takes no input" flag would cover the
  scroll and the click with one rule.
- Turn `cursor-click-to-move` off in uniterm's generated config. This removes the feature for every terminal, which
  is a behavior change beyond the bug.
- While input is off, drop left clicks in the view. This loses selection, which the comment promises.

## Repro

Not run. In a session with `acceptsInput = false`, have the child print an OSC 133 prompt mark with `click_events=1`
and leave the cursor at the prompt. Send a left press and release to the view inside the prompt line. Expected: the
child reads nothing. Suspected: it reads `ESC [ < 0 ; x ; y M`.

## Triage notes (2026-12-12)

The bug holds. This run traced it in the pinned source, `.cache/ghostty/tmp/inspect/src`. It did not run it.

- `mouseDown` and `mouseUp` in `GhosttySurfaceView.swift` pass `mouseMayReach`, then call `ghostty_surface_mouse_button`.
  With input off, `mouseMayReach` is true whenever the child has not asked to hear the mouse.
- On a left release, `mouseButtonCallback` in `Surface.zig` calls `maybePromptClick`. Mouse reporting is not needed.
  It queues `ESC [ < 0 ; x ; y M`, or arrow keys, through `queueIo`.
- `cursor-click-to-move` is on by default. Nothing in the repo sets it.
- No test sends a prompt click. No test prints OSC 133 click marks.

The scroll fix is the pattern. Patch `007-scroll-without-writing.patch` carries a no-write bit into the scroll call. Here
the button call needs the same. Only the release path writes, in `maybePromptClick`. Other button paths already stop in
the view: the middle button and paste need `acceptsInput`, and the right button writes nothing.

Resolved decisions:

- Per-call flag, not a surface-level flag. It matches the scroll fix, and it decides under libghostty's lock.
- Do not put the bit in `input.Mods`. `modsChanged` compares the whole mods value, so a stray bit would redraw on every
  click. Pass it beside the mods instead, through a new export or an extra argument. The result is the same either way.
- Dropping every left click loses selection, and turning off `cursor-click-to-move` changes every terminal. Both are
  worse.

The fix touches `ThirdParty/ghostty-patches/007-scroll-without-writing.patch` or a new patch, `ghostty.h`,
`GhosttySurfaceView.swift`, and `TerminalSessionIntegrationTests.swift`. The artifacts need a Ghostty rebuild.

Expected regression test, in `TerminalSessionIntegrationTests`: run
`/bin/sh -c 'printf "\033]133;A;click_events=1\033\\\\prompt> \033]133;B\033\\\\"; exec cat -v'`. Turn input off. Send a
left down and up with the `point` helper inside the prompt line. Turn input on, send a marker, and assert the screen has
no `^[[<`. Assert that the same click writes `^[[<` with input on. Also assert a drag still selects text.

## Sweep critique (2026-12-12)

The sweep's critic checked the estimate above against the code. It found two decisions that are not trivial, so the
sweep wrote no fix.

1. How far the flag reaches. The triage notes say only the release path writes. That holds only while the view's check
   stays true. `mouseDown` and `mouseUp` check `mouseMayReach` at `GhosttySurfaceView.swift:810` and `:820`, which takes
   and drops libghostty's lock. `mouseButtonCallback` takes the lock again. A child that turns mouse reporting on between
   the two gets a press or release report while input is off. The scroll fix removed this same check-then-act. The race
   is plausible and was not run. The options:
   - Skip only the prompt click under the flag, and keep `mouseMayReach`. The report race stays for clicks.
   - Follow the scroll pattern: always send the left click with the flag, and drop the report under the lock. With the
     mouse captured and input off, a click then either returns early, as today, or falls through to text selection.
     A user can see that difference.
   - Cover motion too. `ghostty_surface_mouse_pos` has the same race for motion reports, and that call has no flag.
     Covering it changes a second export.
2. How the flag crosses the C interface. The options differ in misuse resistance and in the patch to carry:
   - An extra argument to `ghostty_surface_mouse_button`. All six Swift call sites then state their write intent.
   - A new export. It is additive, and only `mouseDown` and `mouseUp` change.
   - A bit above bit 15 of the C `mods` int, masked in the export. The export already truncates to 16 bits, so the bit
     never reaches `input.Mods`. `ghostty_input_mods_e` is shared with key events and motion, so the bit is easy to
     misuse.

Corrections to the triage notes:

- A stray bit in `input.Mods` would redraw only on clicks made with input off, not on every click.
- The `point` test helper never calls `ghostty_surface_mouse_pos`. The regression test must send `.mouseMoved` to the
  cell first, as `testAScrollWritesNoMouseReportWhileInputIsOff` does. It must also pass `modifiers: []`, since `point`
  defaults to Command.
- A new patch file follows the one-patch-per-concern pattern of 001 to 008. No pin changes, since the patch digest is
  already part of the artifact key and the CI cache keys.
