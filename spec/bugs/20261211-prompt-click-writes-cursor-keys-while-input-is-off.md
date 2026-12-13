# A click on a shell prompt may write cursor keys while the terminal's input is off

**Status:** open
**Estimate:** small; no open design decisions. Follow the scroll fix: a per-call no-write flag in the libghostty patch. See Triage notes.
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
