# A click on a shell prompt may write cursor keys while the terminal's input is off

**Status:** fixed 2026-12-12
**Fixed:** 2026-12-12
**Estimate:** medium; two decisions, both settled by this run as best guesses. See "Fix note".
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

## Fix note (2026-12-12)

Confirmed by a test before the fix. With input off, a click on a prompt line that takes clicks wrote
`ESC [ < 0 ; 13 ; 2 M` to the child. The child read it together with the next text sent after input came back.

The fix:

- `ThirdParty/ghostty-patches/009-mouse-without-writing.patch` adds a `no_write` argument to
  `ghostty_surface_mouse_button` and `ghostty_surface_mouse_pos`. Under it, libghostty skips the prompt click, the
  button report, and the motion report. Each check runs under the lock that guards the screen and the mouse mode.
- `GhosttySurfaceView.swift` passes `!acceptsInput` at all eight call sites. Its own check of the mouse mode,
  `mouseMayReach`, is gone.
- `TerminalSessionIntegrationTests.swift` has four new tests: the prompt click with input on, the prompt click with
  input off, a drag that still selects with input off, and a click and a drag on a child that hears the mouse.

What a user sees: a click on a suspended pane writes nothing to its child. Selection still works. Nothing changes for a
pane that takes input, since the argument is false there.

The two decisions the sweep's critic called non-trivial were settled here as best guesses. The user has not approved
them.

1. How far the flag reaches: the button and motion too. The comment on `acceptsInput` says nothing reaches the child, so
   the complete option closes every mouse write. This removes the check-then-act the critic named. With input off and a
   child that hears the mouse, libghostty drops a button before it records any state, as the view did. A child that
   turns reporting on a moment later gets no report either. Not built: skipping only the prompt click, which leaves the
   report race.
2. How the flag crosses the C interface: an extra argument. Every call site must state it, so a new call site cannot
   forget it. Not built: a new export, which leaves the old one callable with no flag, and a spare bit in the mods,
   which key events share. A surface-level flag was also not built. It would keep the same fact in Swift and in
   libghostty.

Limits of the tests:

- The test of a child that hears the mouse passed before the fix, since the view checked first. It pins the rule. No
  test shows the window between the view's old check and libghostty's lock, because that needs a timed race.
- The prompt fixture prints `click_events=1`. The `cl` forms, which write cursor keys, take the same early return and
  have no test of their own.
