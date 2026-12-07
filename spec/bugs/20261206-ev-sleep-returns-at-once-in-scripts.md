# `ev/sleep` in a script returns at once and drops the rest of its function

**Status:** fixed 2026-12-07
**Fixed:** 2026-12-07, by running Janet's event loop after each top-level form of a script run, a package entry, and a
REPL entry. The form now waits for every fiber it started, and Ctrl-C wakes the wait and ends the form's fibers.
`ScriptEventLoopTests` failed on the unfixed code. A module that waits while it loads now fails its import by name,
because the importing form's fiber is the one a wait would resume.
**Estimate:** medium; one design decision, whether the host runs Janet's event loop or refuses `ev/` calls.
**Observed:** 2026-12-06, from a failed hand check, `uterm-019-m6-trusted-click-sound`
**Validation:** confirmed in code, and with a standalone build of the vendored `janet.c` that runs forms the way the
host does. `(ev/sleep 2)` returned the event signal at once, and a `print` after it in the same function never ran.

## Observed

A script that calls `(ev/sleep 5)` does not wait. The host runs each top-level form with `janet_continue` and counts
`JANET_SIGNAL_EVENT` as success, then moves to the next form. See `Packages/UnitermKit/Sources/CJanet/uniterm_janet.c`
near line 3593, with the same test near lines 3847 and 4147. Nothing in the host calls `janet_loop`, so the fiber that
yielded to the event loop never resumes. The form ends early with no error, and whatever followed the sleep in that
function is lost.

`uniterm lint` passes such a script. `docs/scripting.md` near line 595 shows `(ev/sleep 10)` as the way to back off
after `:rate-limited`, so a script that follows the docs retries at once.

The hand check's helper slept with `ev/sleep` before its clicks. All four clicks reached the page before its first
frame, and the tester saw none of the results. The UI tests sleep with `os/sleep`, which blocks and works.

## Fix

The host must either run `ev/` calls or refuse them. Options:

- Run each form's fiber to completion on Janet's event loop, with `janet_loop_fiber` or an equivalent. `ev/sleep` and
  other `ev/` calls then work as Janet documents them. The interrupt and the time bound must still reach a fiber that
  waits on the loop.
- Refuse `ev/` calls: raise an error that names `os/sleep` when a form yields to the event loop, and have `uniterm
  lint` flag them. Scripts then fail loudly instead of running on.

Either way, fix the example in `docs/scripting.md` to use a call that works.

## Repro

Run a script with `(print "before") (defn f [] (ev/sleep 2) (print "after")) (f) (print "end")`. It prints `before`
and `end` with no pause, and never prints `after`.
