# Don't Save does not stop a map write already under way

**Status:** open, not confirmed
**Validation:** not confirmed. Traced from the close question to the save's task. No run showed it.
**Observed:** 2026-12-12, by a critic in a bug sweep, while it checked the reach of the fix for a map save that fails
after its pane closed

## Observed

The user presses Save on a map with unsaved pins, then closes the pane while the write runs. The map still counts as
unsaved until the write succeeds, so the close asks. The user chooses Don't Save. The write goes on, and when it
succeeds the file holds the pins the user just chose not to save.

- `isDirty` in `MapViewerApplet.swift`, near line 1115, stays true until the write succeeds.
- The Save and Save As commands run `Task { await map.save() }`, in `MapViewerCommands.swift` lines 34 and 43.
  Nothing cancels that task on close.
- `shutDown`, near line 899, does not clear the running save.

It may be intended. The user asked for the save first, and the comment near line 1535 says a close means the user
gave the edits up only for the read before the write. No contract was found either way.

## Repro

Not run. The expected steps:

1. Open a map on a slow volume, add a pin, and press Save.
2. Close the pane while the write runs, and choose Don't Save.
3. Let the write succeed, and read the file.

Actual, by the trace: the file holds the new pin.

## Fix

This needs a design call: which of the user's two answers wins.

- The earlier Save wins. The write finishes. This is today's behavior, and the fix is a comment that says so.
- Don't Save wins. The close cancels a write that has not replaced the file yet.
- The close does not ask while a save is under way. It waits for the save, as the Save answer does.
