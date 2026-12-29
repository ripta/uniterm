# The scripting doc says `each-event` raises where it returns

**Status:** open
**Validation:** the code and the doc were read side by side, not run

## Observed

`docs/scripting.md` says that `wait-for` and `each-event` each raise `:timeout`, and `:hidden-kind` when the program
cannot see the kind. `each-event` does neither. It returns `:deadline` when its time passes, as its own docstring says.
It never checks its `:stop-on` kind.

## Who hits it

A script author who follows the doc and waits for a `:timeout` failure. A `:stop-on` kind that is misspelled, or that the
program may not see, never stops the loop. The call then runs to its deadline, 30 seconds unless given, and answers
`:deadline`, with no hint of the cause.

## Cause

`each-event` in `Packages/UnitermKit/Sources/CJanet/uniterm_janet.c` has no check like the one at the top of `wait-for`.
The sentence in "Page Events" of `docs/scripting.md` covers both helpers with one list.

## Fix

The sentence about `:timeout` is wrong for `each-event` and needs correcting. Whether a `:stop-on` kind the program cannot
see should raise `:hidden-kind` at once changes a script-facing answer, so the user decides it. Decide it with
[the two event readers' shape](20261224-the-two-janet-event-readers-are-shaped-differently.md).
