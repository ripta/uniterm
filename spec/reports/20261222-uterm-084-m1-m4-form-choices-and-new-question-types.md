# UTERM-084 M1 to M4: Form Choices Carry a Label and a Detail, and Forms Ask for Email, URL, Date, and Date-Time

<!-- session-report owner: bc01193b-4667-4098-aa84-ca2d58b24d72 -->

Work-queue run started 2026-12-22, row 2 of 2. The run state is in
`20261222-uterm-083-m1-close-waits-for-a-map-save.md`.

## Status

| Milestone | Run status |
|---|---|
| UTERM-084 M1 | DONE |
| UTERM-084 M2 | QUEUED |
| UTERM-084 M3 | QUEUED |
| UTERM-084 M4 | QUEUED |

The row has no dependency. It starts from "Finish the UTERM-083 M1 row". A fix for a flaky image zoom test, found in
the first row's review, is built beside M1 and lands as its own commit inside this row's range.

## Best guesses from the plan

- `ask choose --other` prints what it prints today, and a free text equal to a label is now refused. The proposal is
  amended to say so.
- A free text equal to a value the user cannot see is accepted. Only labels are refused.
- A free text equal to a label, sent by a button that does not validate, goes as `{"other": ...}`.
- The free text sits last in a `multi` answer, after the values in spec order. Other ticked but empty adds nothing.
- An over-long `url` field holds up to the 32 KiB spec cap, with a message past it, and is never cut in silence.
- An empty `email` or `url` default is allowed and counts as unanswered.
- An `email` or `url` that fails only its length keys, past a button that does not validate, is sent as typed.
- A date with no answer shows a "No date" state, with a control that opens the picker at today.
- The time zone is fixed when the form opens.
- A default whose local time falls outside years 0000 to 9999 is refused when the spec is read.
- `docs/scripting.md` does not change, since it has never described the form spec.

## M1: Choices are objects, and `multi` takes `other`

Status: DONE. Commit: "Give form choices a value, a label, and a detail, and multi a free text", which carries the proposals and
this report.

### What it does

- Each choice of a `choice` or `multi` question is an object with a value, a label, and a detail. A string choice is
  refused with an error that names the field and says choices are objects.
- A `multi` question may set `other`. A free text travels apart from the values, as `{"other": "text"}`, and comes
  last in a `multi` answer. Defaults take the same shape.
- Radios, checkboxes, and the pop-up show labels. A detail shows under its radio or checkbox, as a native subtitle in
  the pop-up's menu, and under the closed pop-up for the chosen item. A resolved tab shows labels.
- `uniterm ask choose` and Janet `ask-choose` build choice objects, accept `--multiple --other`, and unwrap the free
  text, so their output stays plain.
- UTERM-022 carries its "Superseded in part" markers and a Decision Log entry.

### The captures and the probe

Both hook inputs came from Claude Code 2.1.355 in print mode, on the user's account, with a scratch settings file, a
scratch MCP server, and an empty working directory. The As built block holds both, with the session ID, transcript
path, working directory, prompt ID, and tool use ID removed. The longest of the twelve option descriptions is 132
bytes, under the 500-byte detail cap.

A native subtitle renders in a pop-up's menu, and each menu item's accessibility title reads "title, subtitle". So the
pop-up stays, and the scroll box of radios was not built.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| Full `test-package`, in the VM | 7865 tests, 45 skipped, 0 failures |
| `test-helper-sandbox`, in the VM | 17 tests, 0 failures, before the review fixes, which touched no helper or command code |
| `fuzz`, in the VM | 34 tests, 0 failures |
| `QuestionsUITests`, `QuestionsWireUITests`, `FormLayoutUITests`, in the VM | 32 tests, 0 failures |

After the VM runs one C comment line was rewrapped. The package run left four helper crash reports in the VM, each from
the tests' fault injection. One `ImageDecoderHelper` report is stamped 08:03:59, before the run, and showed up under
the same name twice. It looks like an old report that stays in the VM, which was not confirmed. No UI run left a crash
report or reached a process outside the build.

### Scope

The plan's list ran as approved. The reach check found a reach into a wire format, the form spec and its answers, which
the full package suite and the fuzz run cover. No UI class widened: the other classes that open a form ask only text
questions. No shared UI test helper changed. The project has no `test-cost` target. `FieldWidgetTests` took 0.15 s and
`QuestionsAppletTests` 0.54 s in the full run, and the new UI test 4.9 s.

### Failure the work did not cause

`FileReplacementTests.testTwoSavesToOnePathEachReportTheirOwnResult` failed once in the first full package run, at
round 6, with Cocoa error 260 on `race-6.png`. Three reruns of the class alone passed, and the final full run passed.
A separate diagnosis reproduced the cause with a scratch program in the VM: overlapping `replaceItemAt` calls on one
path leave it absent for a moment on macOS 26.6.2, and a further call then fails. It failed 5 rounds in 120,000 with 8
writers. The first row's change to that file did not cause it, since the lines from the existence check through the
replace are unchanged and the scratch program has no such check. See Bugs found.

### Best guesses and deviations

- `ask choose --other` refuses a typed answer equal to a choice, and prints what it printed before otherwise. "How an
  answer marks the free text" is amended. If wrong, the shorthand must accept such text, and the checker's label rule
  needs an exception for it.
- A radio or checkbox with a detail takes "label, detail" as its accessibility title, since the form resets
  accessibility help on every refresh.
- The Other checkbox of a `multi` sits below the scroll box, so it stays in view.
- A checked Other with no text counts for nothing. The first build counted it against `maxItems`, which could block a
  real choice. While the choices fill `maxItems`, the Other field takes no input.
- The free text comes after the values in a `multi` answer, also when an untouched default lists it first.
- The line under the closed pop-up keeps its place when empty, and a question with no details has no line.
- A refused plain default says to write a free text as `{"other": ...}`, when the question sets `other`.

Each has a Decision Log entry marked as a run best guess. No line the user decided changed.

### Review

- CONFIRMED by trace, older than the change: a `choice` or `multi` question with no `choices` key trapped the reader.
  See Bugs found.
- Comment: a C comment still called choices strings. Fixed.
- Note, fixed: a refused old free-text default gave no hint. It now says how to write one.
- Note, fixed: two UTERM-022 markers sat on bullets that still hold. They moved to the text they supersede, and the
  freeze reports nothing on UTERM-022.
- `adr-impact`: no conflict. ADR-13 P4 and C1 and ADR-14 P15 consistent, no ScriptWire message changed, and every
  external version is still 0. Four widget decisions sat only in the As built block, and now have Decision Log entries.
  The line under the pop-up was hidden where the decision says empty. Fixed.

### Bugs found

- A `choice` or `multi` question with no `choices` key crashed the app. The reader force-unwrapped the key. The line
  dates from 2026-11-21. Its test died with signal 5 and "Unexpectedly found nil while unwrapping an Optional value" at
  `FormSpecReader.swift:312` on the unfixed reader. Fixed in the milestone's commit, since the guard sits inside the
  function the milestone rewrote. The reader now refuses, naming `items[0].choices`. The byte fuzzer could not reach
  it, so a second fuzz test drops whole keys. That test did not run on the unfixed code.
- Saves that replace one path at the same moment can fail one of them. Open. Filed as
  `spec/bugs/20261222-three-saves-to-one-path-at-once-can-fail-one-of-them.md`, with a flaky-test entry, committed as
  "File that saves replacing one path at once can fail one of them". The fix is a design call with three options.

### Left to the user

Hearing VoiceOver read a choice's detail, for the pop-up, the radios, and the checkboxes. The run proves rendering and
what the accessibility tree exposes.

### Edits this run did not make

`proposals.py freeze` reports hunks with origin `other` in UTERM-003, UTERM-017, UTERM-042, UTERM-058, UTERM-072,
and UTERM-075. `proposals.py check` reports pending overrides on UTERM-048, 049, 052, 053, and 080.

## A flaky test fixed beside M1

`ImageZoomTests.testZoomingAnAnimationPastTheBitmapBudgetIsRefusedAndRevertsToFit` failed once in the first row's
review run, 8192 bytes over its expected total. Its message printed `prefetched=n.png:8192 gap=0`. The fixture kept a
second image beside the animation, so the pane prefetched it when a gap opened between frame decodes, and a cached
bitmap is charged to the lease. The product is right, and the test's fixture was wrong.

Fixed in "Keep the next image out of the folder in the image zoom budget test". With a prefetch forced before the
assertion, the old fixture failed with "("5768192") is not equal to ("5760000")", and the new one passed.
`ImageZoomTests` ran 29 of 29 in the VM, and `make fmt-check`, `make lint`, and `make check` pass. Neither sighting
was reproduced by timing alone. The entry in `spec/flaky-tests.md` records the sighting, the cause, and the change. It
has no N and no Count line, since both sightings were local.
