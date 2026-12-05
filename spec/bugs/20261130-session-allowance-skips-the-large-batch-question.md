# A session's open allowance skips the large-batch question as if the user had approved the count

**Status:** fixed
**Fixed:** 2026-12-04
**Estimate:** small to medium; two non-trivial design decisions (see Triage 2026-12-04)

## Observed

After the user chooses Allow for This Terminal Session, a program's `uniterm open` with many paths opens all of them
with no question. The open path treats the batch as one the user approved "by name and count", though the user never
saw this batch or its count. The open options' own doc says the count the approval named is the count that opens.

## Cause

`LaunchOpenCoordinator.swift:294` passes `.approvedProgram` for every request with a program anchor. That includes a
request admitted by a session's standing allowance in `ScriptOpen.swift:125`, which asks nothing. `RoutedOpener.swift`
documents `countApproved` as "The user already approved this many files, so the batch confirmation is skipped. The
count the approval named is the count that opens", and `approvedProgram` as "An open the user approved by name and
count".

## Repro

1. In a terminal pane, run `uniterm open` on one file and choose Allow for This Terminal Session.
2. In the same session, run `uniterm open` on a large batch of files, such as 40.
3. Expected, by the doc: either the batch confirmation shows, or the doc says a standing allowance skips it.
4. Actual: every file opens with no question.

## Fix

A design call with two options:

- The allowance covers any batch. Reword the doc on `countApproved` and `approvedProgram` to say that a standing
  allowance also skips the batch confirmation
- The allowance covers opening without a question, not a large batch. Pass the default options for an allowance-admitted
  request, so the router asks about a large batch as it does for the user's own

UTERM-075 bounds how often such a session opens, one Opening turn per command, but not how large one command is beyond
the 256-path wire limit.

## Triage 2026-12-04

The trace holds on the current code. It was not run on screen.

- `ScriptOpen.swift:125` finishes an open with no question when the session's grant holds.
- That open reaches `receiveProgramOpen`, which queues a request with a program anchor.
- `LaunchOpenCoordinator.swift:294` maps any program anchor to `.approvedProgram`.
- `RoutedOpener.swift:122` then skips `approveBatch`.
- A per-command approval names the paths and count, so `countApproved` is true for it.
- A standing allowance names neither. The doc on `countApproved` and `approvedProgram` is wrong for it.
- No test in `RoutedOpenerTests.swift` or `ScriptOpenWindowTests.swift` asserts that a standing allowance skips the question.

The same skip reaches a Launch Services sender's standing grant. `LaunchOpenCoordinator.swift:156` calls
`receiveProgramOpen` for a sender in `grants`, with no question.

Decisions that are not trivial:

1. Whether a standing allowance covers any batch size. Either answer is coherent. Reword the doc, or ask about a large
   batch.
2. If it asks, whether the Launch Services standing grant behaves the same way. The two grants are separate features.

## Decided 2026-12-04

The user chose both:

1. A standing allowance covers opening without a question, not a large batch. A request admitted by a session's
   allowance gets the default open options, so the router asks about a large batch as it does for the user's own open.
   A per-command approval keeps `approvedProgram`, since it names the paths and the count.
2. A Launch Services sender's standing grant follows the same rule. Both standing grants map to the default options at
   the point where a program anchor becomes open options.

## Fix

"Ask about a large batch even under a standing open grant". A program's open now carries what admitted it: a question that named the paths and count, or a standing grant that asked nothing. Only the first skips the router's batch question. A terminal session's allowance and a Launch Services sender's session grant both ask about a large batch, and open a small one with no question. `ScriptOpenWindowTests` and `LaunchOpenApprovalTests` pin both grants. The large-batch tests failed before the fix.
