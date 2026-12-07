# Scrolling a terminal in the alternate screen writes cursor keys while its input is off

**Status:** open
**Estimate:** small; one decision, how a scroll moves the view without reaching libghostty's input path.
**Observed:** 2026-11-27, during the UTERM-043 M1 work on suspended REPLs
**Validation:** confirmed in code, by tracing the scroll path into libghostty at the pinned commit. Not reproduced on
screen.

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
