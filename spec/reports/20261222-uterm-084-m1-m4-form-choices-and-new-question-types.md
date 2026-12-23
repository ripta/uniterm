# UTERM-084 M1 to M4: Form Choices Carry a Label and a Detail, and Forms Ask for Email, URL, Date, and Date-Time

<!-- session-report owner: bc01193b-4667-4098-aa84-ca2d58b24d72 -->

Work-queue run started 2026-12-22, row 2 of 2. The run state is in
`20261222-uterm-083-m1-close-waits-for-a-map-save.md`.

## Status

| Milestone | Run status |
|---|---|
| UTERM-084 M1 | DONE |
| UTERM-084 M2 | DONE |
| UTERM-084 M3 | DONE |
| UTERM-084 M4 | DONE, the user's checks await |

The row is finished: UTERM-084 is implemented, and its row moved to `history.md`. The row has no dependency. It starts
from "Finish the UTERM-083 M1 row". A fix for a flaky image zoom test, found in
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

Status: DONE. Commit: "Give form choices a value, a label, and a detail, and multi a free text", which carries the
proposals and this report.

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

## M2: The `email` and `url` types

Status: DONE. Commit: "Ask for an email address or a URL in a form", which carries the proposal and this report.

### What it does

- `email` and `url` are question types. Each takes `default`, `placeholder`, `minLength`, and `maxLength`. A
  `pattern` is refused, with a pointer to a `string` question.
- `email` is checked against RFC 5321's `Mailbox`, with a local part of at most 64 octets and an address of at most
  254. `url` is checked against RFC 3986's `URI`. Both checks are hand-written single passes over bytes, with no
  regular expression.
- No path cuts an address or a URL into another valid one. The `email` field stops at 1024 bytes, which the check then
  refuses. The `url` field holds up to 32 KiB and refuses a larger edit whole, with a notice. Past a button that does
  not validate, an answer that fails its grammar or its cap is sent as `null`.
- An `email` or `url` field has its own field editor with text replacement, spelling correction, smart quotes, smart
  dashes, and the other substitutions off, so the text stays as typed.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| Full `test-package`, in the VM | 7882 tests, 45 skipped, 0 failures |
| `fuzz`, in the VM | 35 tests, 0 failures |
| `QuestionsUITests`, `QuestionsWireUITests`, in the VM | 32 tests, 0 failures |

The package run left five helper crash reports in the VM, each from the tests' fault injection, one of them the
`ImageDecoderHelper` report stamped 08:03:59 from before the run. No UI run left a crash report or reached a process
outside the build.

### Scope

The plan's list ran as approved. The changed files sit in the same paths as M1's, whose reach check found a reach into
a wire format, and the full package suite and the fuzz run already answer a reach. No separate reach check ran for M2.
No shared UI test helper changed. `AddressGrammarTests` takes under 0.01 s, and the new UI test 3.7 s.

### Best guesses and deviations

The lookahead plan held, with three changes: the 32 KiB limit is a formatter that refuses the edit before the field
takes it, so undo stays right; no `fieldByteLimit` property was added; and "a integer question" in an older message
was fixed with the new wording.

Rulings made before the build, each a best guess:

- `maxLength` lowers neither the answer cap nor the widget's cut.
- An address literal tagged `IPv6` must hold an IPv6 address. Other tags follow RFC 5321's general address literal.
- No DNS label limit beyond the 64 and 254 limits. `url` is RFC 3986's grammar and nothing more, so `https://`,
  `x:`, and `http://256.256.256.256/` are accepted.
- Nothing is trimmed. A space before or after gets its own message.
- The `email` budget count is 1024.

Made during the build and the review:

- The quotes of a quoted local part count toward its 64 octets.
- A composition that ends past the 32 KiB limit is taken back whole. Marked text may pass the limit while it is open.
- The notice takes no room until the first refusal, then keeps its place, so the form moves once.
- An `email` or `url` field has its own field editor, in place of changing and restoring the window's shared one.

Each has a Decision Log entry marked as a run best guess. No line the user decided changed.

### Review

- CONFIRMED: a non-ASCII address got a message that showed the shape already typed. Fixed, with a row that failed
  first.
- Comment: the widget's class doc said every widget enforces the reader's caps. Fixed.
- PLAUSIBLE, then confirmed by a failing test: text replacement and smart dashes changed a typed address. The test
  typed `a--b@omw` and read back `a—b@On my way!` on the unfixed code. Fixed. The test pins the dash and replacement
  substitutions themselves, and spelling correction only as a setting, since nothing made it fire.
- Note, fixed: an input-method commit at the 32 KiB edge left part of the composition in the field while the notice
  said the edit was not made.
- Note, fixed: the long adversarial inputs never reached the address scanner, since each was past 254 bytes.
- The reviewer compared the grammars with a separate translation of the ABNF over 800,000 generated strings, with no
  disagreement.
- `adr-impact`: no conflict. ADR-13, ADR-14 P15, ADR-08, and ADR-07 consistent. Six decisions stated by no decision
  text now have Decision Log entries.

### Bugs found

- A misapplied keyword on an `integer` question said "a integer question". Fixed in the milestone's commit, since it
  shares the helper that words the new types' message.
- A `string` question's field lets text replacement rewrite what the user types. In a probe, a typed `a@omw` and a space
  became `a@On my way!`. It is older than M2. Open. Filed as
  `spec/bugs/20261222-a-string-question-lets-text-replacement-rewrite-what-is-typed.md`, committed as "File that a
  string question lets text replacement rewrite what is typed". Which `string` questions should keep their text as
  typed is a design call.

### Left to the user

Hearing VoiceOver read the 32 KiB notice. No screenshot of the notice was taken.

## M3: The `date` and `date-time` types

Status: DONE. Commit: "Ask for a date or a date and time in a form", which carries the proposal and this report.

### What it does

- `date` and `date-time` are question types, each with a native picker. A `date` answers `YYYY-MM-DD`. A
  `date-time` answers RFC 3339 with the user's local offset.
- An answer is built with integer arithmetic on the proleptic Gregorian calendar and padded by hand. No calendar,
  locale, or date formatter touches it.
- An untouched `date-time` default answers its own instant with every digit of its seconds and fraction, moved to the
  local offset. An edit answers to the minute, with seconds `00`.
- A question with no answer shows "No date" and a Choose control. Choose answers at once with today, or the current
  minute. Clear returns an optional question to no answer.
- The time zone, calendar, locale, and clock are read once when the form opens, at one place in the applet, and passed
  down. Tests set all four.
- A resolved tab shows the date in the user's own format.

### The probes

- `NSDatePicker` gets Return and Escape in its own key handling and passes them to the form.
- A typed digit that could take a second one is not committed when a button is clicked. A press now asks the picker to
  commit first. Without that, a test answered the old month.
- The calendar overlay stays off. Escape closed it without cancelling the form, but Return neither submitted nor closed
  it, and the next click on OK did not submit.
- The system's `gregorian` and `iso8601` calendars both show Julian dates before 1582-10-15, in the picker and in a
  date formatter. The picker draws no era, so year 0000 draws as year 1.
- Tab and Shift-Tab went round the picker's parts and never left it. They now go to the form's Tab order.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| Full `test-package`, in the VM | 7923 tests, 45 skipped, 0 failures |
| `fuzz`, in the VM | 36 tests, 0 failures |
| `QuestionsUITests`, `QuestionsWireUITests`, in the VM | 34 tests, 0 failures |

The package run left five helper crash reports in the VM, from the tests' fault injection, one of them the old
`ImageDecoderHelper` report stamped 08:03:59. No UI run left a crash report or reached a process outside the build.

### Scope

The plan's list ran as approved. The changed files sit in `QuestionForm`, `QuestionsApplet`, their tests, and
`UITests/QuestionsUITests.swift`, the same reach as M1's, which the full package suite and the fuzz run answer. No
separate reach check ran. No shared UI test helper changed. `DateFieldTests` runs 26 tests in 0.34 s, `CivilTimeTests`
8 in 0.95 s, and the two new UI tests take 4.1 s and 2.1 s.

### Best guesses and deviations

Rulings made before the build:

- The year range of a `date-time` default does not depend on the user's zone. A default outside
  `0000-01-02T00:00:00Z` to `9999-12-30T23:59:59Z` is refused for everyone, so a spec reads the same for every user.
  This replaces the plan's guess of a refusal by local time. If wrong, the reader takes a zone and refuses by it.
- A `date-time` default is capped at 64 bytes. A zero offset is written `+00:00`. A space in place of `T` and an empty
  default are refused. Neither type takes `placeholder`.
- Before 1582 the picker and the resolved tab show the day the answer names.

Made during the build and the review:

- A calendar is asked how it reads two days of the year 1500. One that has the Gregorian months and is Julian there
  gets its shown day converted, so shown and answered agree. No list of calendars is kept. A test walks all 27
  identifiers, and each is compared or named as lunar, lunisolar, or having its own months.
- A `date` picker runs in UTC, since a date names a day with no zone. The form's zone only finds today.
- A year typed into a year-0000 default becomes a year of the common era. Year 1 cannot be typed there, and stepping
  reaches it. The mouse stepper path has no test.
- A local time the clock skips becomes the time after the gap when typed or stepped up onto, and the time before it
  when stepped down onto.
- The lookahead plan's reader zone, its Return and Escape overrides, and its pickable-range helpers were dropped, since
  the rulings and the probes made them unneeded.

Each has a Decision Log entry marked as a run best guess. No line the user decided changed.

Left undone, named in the As built block: the second of two equal local times at a clock change cannot be picked, and
a default on 1582-10-05 to 10-14 shows ten days later while it still answers as written.

### Review

- CONFIRMED: a Buddhist, Japanese, or Republic of China calendar showed a different month and day than the script
  got, for any date before 1582-10-15. Each showed `02-20` for `03-01`. Fixed, with tests that failed first.
- Comment: one doc comment packed several ideas. Fixed.
- Note, fixed: a date the zone skipped showed as the next day. Under Pacific/Apia, `2011-12-30` showed and answered
  `2011-12-31`. Fixed by the UTC date picker, with a test that failed first.
- Note, fixed: a year typed into a year-0000 default did nothing. The test read no answer at all before the fix.
- The reviewer checked all 3,652,425 days from 0000 to 9999 against an independent computation.
- `adr-impact`: no conflict. ADR-13, ADR-14 P15, ADR-08, and ADR-07 consistent, and the clock flows explicitly, per
  the applet-attribute rule. Four gaps in the decision text now have Decision Log entries.

### Bugs found

None outside the milestone. The UI build warns about an unused result at `App/QuestionsTestHook.swift:129`, in a file
no milestone of this row touches. It is not fixed.

### Left to the user

Hearing what VoiceOver says for the date picker.

## M4: The user's checks

Status: DONE, with the user's checks still waiting. Commits, in order: "Give a date picker room for its last
character", then "Keep screenshots of the new form questions for review", which carries the proposal and this report.

### What it does

M4 changes no product code. Two tests in `QuestionsUITests` keep sixteen screenshots, eight states in light and in
dark, under the review name `form-choices-and-new-types`. Each test asserts only that a state is present before it
captures it. The time zone and locale are fixed at launch, and the long URL is built with the text system's kill and
yank, so no pasteboard is written.

M4's check list now also names the three VoiceOver checks that M1, M2, and M3 left to the user, so one milestone lists
every check that waits. The first check is unchanged.

### The screenshots

They are in `.build/reviews/form-choices-and-new-types/` under the repo root, which git ignores. Each name has a
`light-` and a `dark-` file.

| Name | What it shows |
|---|---|
| `choice-details.png` | Three radios, two with details. Below them a closed pop-up with its detail line. |
| `popup-open.png` | The open pop-up menu, with a subtitle under each item. |
| `multi-other.png` | Three checkboxes with details, and Other ticked with text. |
| `multi-long.png` | A scroll box of ten choices with details, and Other below it. |
| `address-errors.png` | An `email` and a `url` field, each with its refusal. |
| `url-notice.png` | A `url` field at its 32 KiB limit, with the notice. |
| `dates.png` | A set `date` and `date-time`, and one of each at "No date". |
| `resolved.png` | A resolved tab with labels, the free text, and both dates in the user's format. |

This Mac has no `xcresulttool`, so the hand-check collector cannot run here. The files were taken from the result
bundle's own objects. The hand-check bundle was not regenerated.

The implementer and the reviewer each opened all sixteen, and the coordinator opened four. Each shows the state its
name says, in the right appearance.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| `DateFieldTests`, `FieldWidgetTests`, `FormSessionTests`, `QuestionsAppletTests`, `QuestionsTabReportTests`, in the VM | 124 tests, 0 failures |
| `QuestionsUITests`, `FormLayoutUITests`, in the VM | 0 failures. The log reports 31 tests, then 32 |

The first UI run of the new tests failed both, on an assertion of the tests' own: a submitted form's result carries
`action`, not `outcome`. The assertion was fixed, and the run then passed. No VM run left a crash report or reached a
process outside the build.

### Scope

The plan's list was `QuestionsUITests`. It widened when the picker fix changed the date widget: the package classes
for the questions applet and `FormLayoutUITests` joined it. The fix is local to one widget's reported width, so the
full package suite did not run again. No shared UI test helper changed.

### Review

- The M4 diff is clean. No wait in the new tests is a fixed delay, no test drives another app, and none writes a
  pasteboard.
- CONFIRMED on screen, a defect from M3: both date pickers cut their last character at the field's right edge. See
  Bugs found.
- Note, fixed: M2's As built block did not say that hearing its notice is left to the user.
- `adr-impact`: no ADR governs UI tests, screenshots, or checks left to a person.

### Bugs found

- A date picker cut its last character. On macOS 26 the picker measures its width without the inset it draws its
  stepper with, so the field came up 3 points short. Fixed in "Give a date picker room for its last character". Its
  test failed first in four locales, for example "295 != 297" for an `en_US` date. A test of the reported size would
  pass on the broken code, so the test compares the last drawn column of text with the same picker given spare room.
  macOS 27 does not clip. The retaken screenshots show both characters whole.

### Left to the user

- Review the sixteen screenshots and confirm the layout.
- Hear VoiceOver read a choice's detail, for a radio, a checkbox, and a pop-up item.
- Hear VoiceOver read the notice when a `url` field refuses an edit past 32 KiB.
- Hear what VoiceOver says for a date picker, its "No date" state, Choose, and Clear.

Three things to look at in the screenshots:

- `url-notice.png`: OK is disabled, and the only message names the field's 32768-byte limit. A `url` answer is
  capped at 4096 bytes, and nothing says so while the field has the keyboard.
- `dates.png`: the space after the last character is tighter than the space before the first.
- `light-address-errors.png`: a faint round halo sits near the disabled OK button. It may be a button transition caught
  part-way, which was not confirmed.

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

## Row review

The review ran over the row's eight commits. Its fixes are in "Keep a resolved tab's seconds, and say Choose and URL
in new messages",
which carries the proposals and this report.

- CONFIRMED: a year-0000 `date-time` lost its seconds on the resolved tab, since the template used for an era has no
  seconds field. Fixed, with a test that failed first, reading "Jul 15, 1 BC at 10:00 AM".
- Proposal: UTERM-022's new Decision Log entry left out the four new types. A second entry now names them, their caps,
  and UTERM-084. The freeze reports nothing on UTERM-022.
- Proposal: no entry recorded that a free text equal to a label, past a button that does not validate, is sent as an
  `{"other": ...}` record. Recorded, as a run best guess. It follows UTERM-022's rule that such a button submits
  unchecked.
- Note, fixed: choice questions kept their own copy of the Clear link styling. They use the shared helper now.
- Note, fixed: the fuzz seed had no `boolean`, `text`, `integer`, or `color` question and missed six keys.
- Note, fixed: the two Claude Code ideas in `spec/ideas.md` still said the form spec blocks them. Only the statements
  this row made false changed, and neither idea's status.
- Note, not a finding: M4 is DONE with the user's checks unheld, as the approved plan says. Once the proposal is
  implemented it is frozen, so a check that fails needs a fix outside it.
- `adr-impact`: no conflict across the four milestones, and no version should have moved. ADR-13, ADR-14, ADR-08,
  ADR-07, and ADR-04 consistent. No decision earns an ADR. Three ADVISORY notes against ADR-17, which is proposed: the
  new messages said Pick beside a Choose button, and a `url` question's space message said address. Both fixed. The
  third stays for the user: the empty state reads "No date" on a `date-time` question too.
- `adr-impact`, on the applet-attribute rule: text substitution is state the system hands a text field without a
  word. The run turned it off for `email` and `url` fields as a best guess, and filed the `string` case. Both go to
  the user as explicit decisions in the final report.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| Full `test-package`, in the VM | 7925 tests, 45 skipped, 0 failures |
| `fuzz`, in the VM | 36 tests, 0 failures |
| `QuestionsUITests`, `QuestionsWireUITests`, `FormLayoutUITests`, in the VM | 37 tests, 0 failures |

The sixteen screenshots were taken again from this run, so they show the final code. The package run left four helper
crash reports in the VM, from the tests' fault injection. No UI run left a crash report or reached a process outside
the build. The scope is the row's list again, since the fixes sit in the same paths.

## Final review

The final review of the whole run is in `20261222-uterm-083-m1-close-waits-for-a-map-save.md`. For this row it corrected
one As built line, which said one UI test keeps the screenshots where two do.
