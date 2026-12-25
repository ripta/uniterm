# The two Janet event readers are shaped differently

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the interfaces uniterm offers to scripts and programs against ADR-17, principle P3. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted. P3 says one thing keeps one name and is
handled the same way throughout those interfaces.

Janet has two readers of events. One reads the events of the commands a script declared. The other reads a browser
tab's page events. Each has a call that waits for one event and a call that loops over events. The two pairs differ
in four ways:

| | Command events | Browser page events |
|---|---|---|
| Wait for one | `(uniterm/next-command reader &opt timeout)` | `(browser/wait-for reader kind deadline ...)` |
| The time limit | optional, and named `timeout` | required, and named `deadline` |
| When the time passes | returns nil | raises a `:timeout` failure |
| Loop | `(uniterm/each-command reader handlers &opt stop)` | `(browser/each-event reader handler &named ...)` |
| The handler | a struct from a command name to a function | one function |
| The stop rule | positional, as `stop` | named, as `:stop-on` |
| What names an event | a keyword under `:name` | a string under `:kind` |

The loops also end differently. `each-command` has no time limit. `each-event` takes `:deadline`, which is 30000
when not given, and returns `:deadline` when it passes.

An author who learned one reader cannot predict the other.

## Cause

The path is `Packages/UnitermKit/Sources/CJanet/uniterm_janet.c`.

- Line 2847: a command event's name is made a keyword, under `:name`.
- Lines 2860-2873: `next-command` takes an optional timeout and returns nil when it passes.
- Lines 2882-2894: `each-command` takes a struct or table of handlers and an optional positional stop rule.
- Lines 3060-3075: `wait-for` takes a required deadline and raises a `:timeout` failure. Its docstring on line 3063
  calls the kind "a string such as \"navigation-finished\"", and line 3065 makes the kind a string.
- Lines 3077-3083: `each-event` takes one handler, and the named options `:deadline` and `:stop-on`.

## Repro

Call `(uniterm/next-command reader 100)` and `(browser/wait-for reader "navigation-finished" 100)`, with no event on
the way in either.

Expected: both report the passed time the same way.

Actual: the first returns nil, and the second raises a struct of `:kind :timeout`.

## Fix

No fix has been chosen. It needs these design calls:

- What a wait does when its time passes. The options are to return nil in both, or to raise a `:timeout` failure in
  both.
- Whether the time limit is required, and which word names it. The options are `timeout` or `deadline`.
- What the loop takes. The options are a struct of handlers in both, one handler in both, or a loop that takes
  either.
- How the stop rule is passed. The options are positional in both, or named `:stop-on` in both.
- What names an event. The options are a keyword in both, or a string in both. The key is a call too: `:name` or
  `:kind`.
- Whether `each-command` gains a time limit, or `each-event` loses its default.

The scripting and driver interfaces are external wires at version 0. Under ADR-13, carve-out C1, a rename may land
in place, without a new version.

## Chosen fix

Chosen 2026-12-24: the two readers take one shape.

The shape itself is not chosen yet. It is to be written up as a short design and approved before anything is built. The
design calls in the Fix section stay open until then.
