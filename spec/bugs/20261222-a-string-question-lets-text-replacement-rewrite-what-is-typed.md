# A `string` question's field lets text replacement rewrite what the user types

**Status:** open
**Validation:** confirmed by a probe during the build of the `email` and `url` question types. No test in the repo
shows it for a `string` question.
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
