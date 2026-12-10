# The quit guard's comment says every route to quit passes through it, which is not known for a logout

**Status:** open
**Found:** 2026-12-10, while writing hand-check guides

## Observed

The doc comment on `UnitermApplication.holdsQuit` says: "Every route to quit passes through `terminate(_:)`, so one
guard here covers the Quit menu item and a quit Apple event" (`App/UnitermApplication.swift:13-14`).

UTERM-051's M2 As built says this is not known: "Whether every quit Apple event, such as a logout's, passes through
`terminate(_:)` rests on AppKit's routing, which is not documented here"
(`spec/proposals/UTERM-051-launch-reads-the-layout-off-the-main-thread.md:400-401`).

The comment states as fact what the proposal records as open. A reader of the code would take the guard as complete.

## Cause

The guard was added after two UI runs showed that a second Cmd-Q ended the process while the first quit waited on the
layout read. Cmd-Q goes through the Quit menu item to `terminate(_:)`, and the override at
`App/UnitermApplication.swift:19-26` drops it. `LayoutUITests` proves that route. UTERM-051's As built names no test
and no probe that sends a quit Apple event, or a logout's, while a quit is held.

If a logout's quit does not pass through `terminate(_:)`, the guard misses it. The same As built block says what
follows: the process ends at once, the delegate is not called again, and the launch does not finish.

## Repro

Not run. The claim cannot be read from the code. A probe settles it:

1. Start a debug build with `UNITERM_TEST_HOLD_LAYOUT_READ` set to a file that does not exist yet, so the layout read
   is held.
2. Press Cmd-Q once, so a quit waits.
3. Send the app a quit Apple event, as `osascript -e 'tell application "uniterm" to quit'` does. Then repeat with a
   real logout.
4. Expected, by the comment: the log says "A repeat quit during the layout read was dropped" each time, and the
   process lives until the read is released. If the line is missing and the process ends, the comment is wrong and the
   guard has a hole.

## Fix

- Run the probe. If both routes reach `terminate(_:)`, keep the comment, and correct UTERM-051's As built with the
  result. If one does not, guard that route too, where the Apple event is handled, and then the comment holds.
- Until the probe runs, the comment should say what is proved. The Quit menu item is proved by `LayoutUITests`. A quit
  Apple event and a logout are assumed.

Rewording alone leaves the possible hole in place. The probe is the fix that settles the behavior.
