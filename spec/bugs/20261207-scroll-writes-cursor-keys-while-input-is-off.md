# Scrolling a terminal in the alternate screen writes cursor keys while its input is off

**Status:** open
**Estimate:** small; one non-trivial decision, how a scroll moves the view without reaching libghostty's input path. See Triage notes.
**Observed:** 2026-11-27, during the UTERM-043 M1 work on suspended REPLs

## Observed

`acceptsInput` in `Packages/UnitermKit/Sources/TerminalSurface/GhosttySurfaceView.swift` near line 153 says: "While
false, nothing reaches the child." It then says a mouse event goes to libghostty only when the child has not asked to
hear the mouse, so scrollback still works and no report is written.

`scrollWheel(with:)` near line 841 checks `mouseMayReach`, which is true when the child has not captured the mouse. It
then calls `ghostty_surface_mouse_scroll`. In libghostty, `scrollCallback` in `src/Surface.zig` at the pinned Ghostty
commit turns a scroll into cursor keys when three things hold. The terminal is in the alternate screen. No mouse
reporting is on. Mode 1007, alternate scroll, is set, and its default is on. It writes `ESC [ A` or `ESC [ B`, or the
`ESC O` forms, to the pty for each line. That is the same state in which `mouseMayReach` lets the scroll through. So
the child gets input while input is off. No patch under `ThirdParty/ghostty-patches` touches that path.

Only the REPL turns input off today, in `ReplApplet.swift` near line 296, while its helper is suspended. The REPL's
line editor does not use the alternate screen. Code the REPL runs can switch to it by printing `ESC [ ? 1049 h`. A
scroll over the suspended pane then queues cursor keys, which the helper reads when it continues.

## Fix

The C API has no call that says whether a scroll would write. `ghostty.h` at the pinned commit offers
`ghostty_surface_mouse_captured` and nothing about the alternate screen. Options:

- While input is off, send no wheel to `ghostty_surface_mouse_scroll`. Move the viewport with the binding action
  `scroll_page_lines` through `ghostty_surface_binding_action`, which never writes to the pty. Scrollback keeps working.
- While input is off, drop every wheel. This keeps the contract but loses scrollback, which the comment promises.
- Patch libghostty to expose the alternate-screen state, and drop the wheel only there. This adds a patch to carry.
- Rewrite the comment to allow cursor keys from a scroll. This withdraws the contract.

## Repro

In a REPL pane, print `ESC [ ? 1049 h` and leave the screen up. Suspend the helper with `kill -STOP` on its pid. Scroll
over the pane, then continue the helper with `kill -CONT`. Expected: the helper reads nothing. Actual by the trace: it
reads one cursor-key sequence per scrolled line.

## Triage notes (2026-12-07)

The bug still holds. This run traced it. It did not reproduce it on screen.

The pin has moved since the filing. `ghostty.pin` now names v1.4.0, commit `83fb95624b04`. The trace below is against that
source, from `.cache/ghostty/dl/83fb95624b0439ee660c2679b43b38c8b63769cd.tar.gz`.

- `scrollWheel(with:)` in `GhosttySurfaceView.swift` passes `mouseMayReach`. With input off, that is true whenever
  `ghostty_surface_mouse_captured` is false. It then calls `ghostty_surface_mouse_scroll`.
- `ghostty_surface_mouse_scroll` in `src/apprt/embedded.zig` calls `Surface.scrollCallback`.
- `scrollCallback` in `src/Surface.zig` writes `ESC [ A/B` or `ESC O A/B` through `queueIo(.write_stable ...)` when the
  active screen is alternate, `mouse_event` is `.none`, and `mouse_alternate_scroll` is set. Mode 1007 defaults to on in
  `src/terminal/modes.zig`.
- `mouseCaptured` is `mouse_event != .none`. So `mouseMayReach` and the write condition are both true in the same state.
- Outside the alternate screen, the same function only calls `terminal.scrollViewport`. That never writes to the pty.
- `scroll_page_lines` in `Surface.zig` queues `scroll_viewport`, which also never writes. In the alternate screen there
  is no scrollback, so skipping the wheel there loses nothing.

Decisions the fix forces:

- Which of the listed fixes to take. Two are complete and equal on correctness. Driving the viewport from Swift with
  `scroll_page_lines` adds no patch. It must redo libghostty's pending-scroll accumulator, the precise versus discrete
  scaling, and momentum, and it can drift from them. A small libghostty patch that exposes whether a scroll would write
  keeps libghostty's scroll math exact, but adds a sixth patch to carry through every pin bump. Neither option is clearly
  better, so the choice is the user's.
- The other two listed options are not complete. Dropping every wheel loses the scrollback the comment promises.
  Rewriting the comment withdraws the contract.

The regression test would fail on the current code. Start `/bin/sh -c 'printf "\033[?1049h"; exec cat -v'` in a session
with `acceptsInput = false`. Send a wheel event to the view with a synthesized `CGEvent` scroll. The tty echoes `^[[A`
for each cursor key, so the screen shows it. Assert the screen has no `^[[`. This sits beside
`testASessionThatTakesNoInputSendsNothingToTheChild` in `TerminalSessionIntegrationTests.swift`. Whether the view can be
built in a package test is not checked.
