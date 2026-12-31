# The two Janet event readers are shaped differently

**Status:** open
**Estimate:** large; changes a published script interface. Open: which differences count, what a passed time does,
whether a limit is required and what it is named, what the loop takes, how the stop rule is passed, what names an event
and under which key, and whether both loops have a time limit. A second reading on 2026-12-30 added three: whether
the seven `await-` helpers change too, whether a loop's passed time returns or raises, and whether a hidden `:stop-on`
kind raises. See "Critique 2026-12-30"
**Purpose:** the two readers let a script wait for and loop over events, per `docs/scripting.md:1057-1070` and
`docs/scripting.md:1299-1302`, and an author should learn their shared behavior once, per
`spec/adr/ADR-17-interface-consistency.md:38-41`
**Reach:** a script author who uses both documented readers, such as one writing a controller that declares commands and
also drives a browser tab it opened. Traced from the docs and helpers. No shipped example uses both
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

## Triage 2026-12-29

### Confirmed

The package tests `ScriptCommandsJanetTests` and `ScriptBrowserJanetTests` ran in the VM. 50 tests passed. They
assert both halves of the repro: `next-command` returns nil when its time passes, and `wait-for` raises a
`:timeout` failure. The other differences in the table were read in the code and match it. Nothing was run in the app.

The table leaves out two differences:

- The stop rules differ in what they accept. `each-command` takes a name, a tuple or array of names, or a function.
  `:stop-on` takes one kind.
- `each-event` and `wait-for` take `:on-drop` and `:on-dialog`. The command calls only raise on a drop.

### Is it a bug?

Yes, in part. ADR-17 P3 says an interface names the same thing by the same word and "handles it the same way
throughout". A time limit is one thing. It is named `timeout` in one reader and `deadline` in the other, and its
passing returns nil in one and raises in the other. The stop rule is also one thing passed two ways.

The case that it is intended is real. UTERM-024 "The declaration" specifies that `next-command` returns nil on
timeout. UTERM-019 "Script helpers" specifies that `wait-for` raises it. A controller polls for a command, so a quiet
period is normal. A script waits for a page event that it expects, so a missing one is a failure. The other `await-`
helpers also take a `deadline` and raise `:timeout`. This explains the two behaviors, but not the two words. Both
proposals predate P3, and UTERM-024 says `each-command` calls a handler per event "as UTERM-019's `each-event`
does".

Two rows of the table are weak. A command's `:name` is a name the script declared. A page event's `:kind` is one of
uniterm's event types. The handler struct follows from that: command names are a known set that `each-command` checks.
These may not be one thing under P3.

The harm is to a script author who uses both readers, such as a controller that also drives a browser tab. No crash,
hang, or lost data was found.

### Cost of a change

The interface is at version 0, so a change lands in place. An old script must still be refused or read with its old
meaning. Two changes would break that:

- If `wait-for` returns nil, a script that relies on the raise carries on as if the event came.
- If `next-command` raises, `examples/presenter/presenter.janet` counts each quiet poll as a failed read and stops.

A change touches the helpers and their docstrings in `uniterm_janet.c`, `docs/scripting.md`, the presenter example,
the two test classes above, `PresenterExampleTests`, and the UI tests whose scripts call these functions. UTERM-019 and
UTERM-024 need amendments.

## Triage 2026-12-30

The helpers and the two test classes have no commit since 2026-12-28, so the 2026-12-29 test run still stands. Nothing
was built or run today.

The "Chosen fix" above is recorded. It cites no answer from the user, and who made it is not confirmed. By its own
text, it leaves the shape open. No design call in the Fix section is settled by a user answer or an ADR.

What records the present behavior, all under `spec/proposals/` unless named otherwise:

- `UTERM-019-browser-automation.md:650-663` gives the shapes of `wait-for` and `each-event`, string kinds, the
  `:timeout` failure, and the stop rule. It is credited to no user. The log entries at lines 1533-1537 and 1886-1888
  that record it are marked autonomous.
- `UTERM-024-controller-input-channel.md:399-401` gives the shapes of `next-command` and `each-command`, with keyword
  names. The log entries at lines 706-707 and 814-827, which record the helper names, the stop rule, and the wait with
  no timeout, are marked autonomous.
- `ScriptCommandsJanetTests.swift:133` asserts that `next-command` returns nil when its time passes.
  `ScriptBrowserJanetTests.swift:389-391` asserts that `wait-for` raises `:timeout`, and line 561 that `each-event`
  returns `:deadline`. Both files are in `Packages/UnitermKit/Tests/ScriptRuntimeTests/`.

One more source bears on the name of the time limit. `docs/interface-guidelines.md:118` says "A command that waits
takes its limit as `timeout-ms`." These helpers are Janet functions that take the limit by position, so whether the
line covers them is open. It would make `timeout-ms` a third candidate beside `timeout` and `deadline`.

## Critique 2026-12-30

A second reading upheld the report, by reading the code and the docs. Nothing was run.

No source says the difference is intended. Each shape is recorded apart, and `UTERM-024-controller-input-channel.md`,
lines 400-401, says `each-command` works "as UTERM-019's `each-event` does". A `next-command` that returns nil can be
defended as polling, which `presenter.janet` does at line 1098. That does not cover the split between `timeout` and
`deadline`, or the two stop rules.

Three design calls the list above leaves out:

- Whether the seven `await-` helpers change too: `await-result`, `await-bytes`, `await-find`, `await-cookies`,
  `await-body`, `await-debug-result`, and `await-raw-result`. Each takes a `deadline` by position, at lines 3180-3543
  of `uniterm_janet.c`, and the two bodies read raise `:timeout`. A change to `wait-for` alone moves the difference
  inside `uniterm/browser`.
- Whether a loop's passed time returns or raises. `each-event` returns `:deadline`, at lines 3077-3103, where `wait-for`
  raises. The call above on a passed time covers a wait only.
- Whether a `:stop-on` kind the program cannot see raises `:hidden-kind`.
  [The scripting doc says each-event raises where it returns](20261228-the-scripting-doc-says-each-event-raises-where-it-returns.md)
  leaves that to this bug.

Two constraints:

- `docs/interface-guidelines.md`, lines 119-121, says sibling commands take the same shape. The triage cites line 118
  only.
- The event keys `:pane` and `:window`, at line 2847 of `uniterm_janet.c`, belong to
  [the pane-id naming bug](20261224-some-messages-say-pane-and-window-where-the-rest-say-pane-id.md). Both bugs edit
  that line and its docstring.

More places a fix touches:

- Callers of `each-command`: `UITests/MenuBarUITests.swift`, line 371, `UITests/PaneTreeUITests.swift`, line 321,
  `UITests/UnitermUITestCase.swift`, line 514, and `DeclaredFileRunTests.swift`, lines 874-917. `UnitermUITestCase` is
  a shared UI test helper, so a change there calls for the full UI suite.
- Callers of the browser's readers in `BrowserRemoteUITests`, `BrowserFullscreenUITests`, and `ScriptLintTests`.
- The function table, at line 924 of `docs/scripting.md`.

Not checked: how Janet treats a stop rule passed by position to a signature that takes it by name.
