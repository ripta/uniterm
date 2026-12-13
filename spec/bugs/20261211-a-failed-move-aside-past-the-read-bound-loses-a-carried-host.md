# A failed move aside past the read bound loses a carried host

**Status:** open
**Validation:** traced, not reproduced, on 2026-12-11
**Estimate:** small, but one non-trivial design decision: which rule decides what a save carries over a file whose
state cannot be pinned (see "Triage 2026-12-12")

## Observed

Traced in `HSTSFile.update`, not run. A file past the 4 MiB read bound that must go aside, such as one with no version,
meets a save that records host A. The move aside fails, for example on a permissions error in the folder. The save
writes nothing and carries A. The list in memory still holds A.

The next save records host B. Its move aside succeeds, and it writes a fresh file that holds only B. A was dropped
from what the save carried. When that save lands, the list in memory becomes what the file holds, plus the changes
still on their way, so A leaves the list at once. A returns only at its next header.

## Cause

A save carries a failed change only while the file is still in the state the failed save saw. See `HSTSFile.Pending`.
A file past the bound has no remembered state: `read` returns nil for it, and nil never matches. So the failed save
records nil as the state it saw, and the next save forgives everything carried, even though nobody else wrote the
file in between.

## Repro

1. Write a file past the read bound with no `version`, in a folder whose permissions refuse the move aside.
2. Record host A, and wait for the save.
3. Restore the folder's permissions. Record host B, and wait for the save.
   Expected: the fresh file holds A and B, and both stay in use. Actual: it holds only B, and A leaves the list.

## Fix

Two options. They differ in what counts as proof that nobody else wrote:

- Remember a state for a file past the bound, its identity and size, so a carried change lands when the next save
  finds the same file. This keeps the one rule every save follows.
- Keep carried changes across a successful move aside. The fresh file has no other writer's entries to protect, so a
  carried change cannot overwrite one.

Found on 2026-12-11, in the final review of the UTERM-072 work.

## Triage 2026-12-12

The loss is confirmed by tracing, not by a run. A triage run writes no test. No existing test covers a failed move
aside past the bound. `HSTSFilePendingTests` has three tests and none of them reaches it.

The trace agrees with the notes above. In `HSTSFile.update`, a whole read past the bound returns state nil. The
`.setAside` branch calls `moveAside`. When that fails, it carries A and sets `pending.seen = state`, which is nil. The
next save reads state nil again. The line `if state == nil || state != pending.seen { pending.forgive() }` then drops A
before the move aside runs.

Two facts bear on the call. The save path is built so a nil state never matches. `Pending` documents it, and UTERM-072
records it: "A file past the bound is a state that never matches." The same entry accepts a related loss for a save
that cannot read the file. That loss errs toward the other instance's file, and the host returns at its next header.
No text names the case here, where the move aside then succeeds and the fresh file holds nobody else's entries.

Non-trivial decision: what a save carries when its file went aside.

- Option 1: pin a state for a file past the bound, by identity and size. Carried changes then land when the same file
  is found again. It keeps one rule for every save. It rests on a weaker proof than the digest the other states use.
- Option 2: skip the forgive when this save moves the file aside. The fresh file has no other writer's entries to
  overwrite, and the old file is kept whole. It is a narrow exception to the rule, in the one branch where the
  rule's reason does not apply.
- Option 3: accept the loss as the recorded tradeoff, and close the bug as by design. The host returns at its next
  header. It leaves the user's carried change dropped though no other writer's data was at risk.

Both fixes are defensible, and nothing in the code, docs, or UTERM-072 picks between them or says the loss is
intended. The user decides. Size is small whichever is chosen. Both touch `HSTSFile.swift`, and the regression test
goes in `HSTSFilePendingTests.swift`. It makes the move aside fail on a file past the bound, saves A, then saves B,
and expects both hosts in the file.
