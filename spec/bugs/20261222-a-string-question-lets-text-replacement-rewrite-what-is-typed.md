# A `string` question's field lets text replacement rewrite what the user types

**Status:** by-design 2026-12-29
**Resolution:** the user confirmed on 2026-12-29 that a `string` field keeps the user's text settings. "Other fields
keep the user's settings." (`spec/proposals/UTERM-084-form-choices-carry-a-label-and-a-detail-and-forms-ask-for-dates-and-links.md`,
line 380), and `testAnEmailOrURLFieldKeepsItsTextAsTyped` asserts it. The rewritten text shows in the field before the
answer is sent. A script that needs exact text sets a `pattern`, or asks with an `email` or `url` question.
**Observed:** 2026-12-22

## Observed

A `string` question in a Questions form takes one line of text. macOS text replacement is on in its field editor, so
a typed word that matches a replacement is rewritten. With the stock `omw` shortcut, a typed `a@omw` followed by a
space became `a@On my way!`. The program then gets text the user did not type, and nothing says so.

A `string` question often asks for an identifier, such as a branch name or a host, where a rewrite is wrong. A
`pattern` on the question refuses most rewrites, since the result fails it. A question with no `pattern` sends it.

The `email` and `url` types do not have this. Their fields use an editor of their own with every substitution off.

## Cause

`TextLineField` in `Packages/UnitermKit/Sources/QuestionsApplet/FieldWidget.swift` (line 102) uses a plain
`NSTextField` for a `string` question, with the window's shared field editor. That editor has automatic text
replacement and spelling correction on. Smart quotes, smart dashes, and link detection are off in it by default.

`AsTypedTextField` in `FieldWidget+AsTyped.swift` (line 8) is the field the `email` and `url` types use.

Spelling correction did not fire in any probe, so whether it rewrites a `string` answer was not shown.

## Repro

Not in the repo. `FieldWidgetTests.testAnEmailOrURLFieldKeepsItsTextAsTyped` shows the method: turn the
substitutions on in the window's editor, type through the real field editor, and run the text check. The same steps on
a `string` question would show the rewrite. Expected: the answer is the text as typed. Actual, by the probe: the
replacement's text.

## Fix

One design call: which `string` questions keep their text as typed.

- Every `string` question uses the as-typed field. A form's one-line answers are then never rewritten. A user who
  relies on a text replacement in a short prose answer loses it there.
- Only a `string` question with a `pattern` uses it. A pattern marks the answer as structured. A structured answer
  with no pattern is still rewritten.
- A new key on the question turns it on. Scripts must then know to ask.

Multiline `text` questions hold prose and should stay as they are.

## Workarounds

A script can set a `pattern` that the rewritten text fails, or ask with a `url` or `email` question where one fits.

## Triage notes, 2026-12-28

The rewrite reproduces. A contract also says it is intended, so only the user can say whether it is a bug.

### Repro

A temporary package test in `FieldWidgetTests`, run in the VM and removed afterwards. It made a `string` question,
typed `a@omw ` through the real field editor with text replacement on, and ran the text check. The field held
`a@On my way! `. The editor already had text replacement and spelling correction on by default in the test process.

### Contract

- `spec/proposals/UTERM-084-form-choices-carry-a-label-and-a-detail-and-forms-ask-for-dates-and-links.md`, lines 379
  and 380: the `email` and `url` fields keep their text as typed, and "Other fields keep the user's settings."
- The same proposal, lines 866 to 868: "`string` and `text` fields are unchanged." That entry is marked an
  autonomous work-queue best guess, not a decision by the user.
- `testAnEmailOrURLFieldKeepsItsTextAsTyped` in `FieldWidgetTests.swift` asserts that a `string` field of the same
  window keeps every substitution on.
- The doc comment of `AsTypedTextField` in `FieldWidget+AsTyped.swift` says the other fields keep the user's settings.

### If it is treated as a bug

The fix is small. The open design call is which fields keep their text as typed, as listed under "Fix". A single-line
`text` question uses the same plain field as `string`, so the choice has to cover it too. A fix also changes the
contract above and the test's last assertion.
