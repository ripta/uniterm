# A session's open allowance skips the large-batch question as if the user had approved the count

**Status:** open
**Validation:** traced in code, not seen on screen. Whether the skip is intended is a design call.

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
