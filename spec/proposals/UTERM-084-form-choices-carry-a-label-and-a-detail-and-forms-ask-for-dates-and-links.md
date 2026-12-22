# UTERM-084: Form Choices Carry a Label and a Detail, and Forms Ask for Email, URL, Date, and Date-Time

**Status:** draft
**Created:** 2026-12-21
**Updated:** 2026-12-21

## Dependencies

- UTERM-022, for the Questions applet, the form spec, its strict reader, and `uniterm ask`

## Impacts

- UTERM-022 — superseded in part. "Questions and answer types": `choice` and `multi` entries become objects, `multi`
  gains `other`, and four types join the table. "Risks", the entry "The form spec becomes a published contract": its
  rule that new keys are additive gives way to "The form spec is a version-0 contract" below. "Risks", the entry
  "`uniterm ask`'s output and exit codes become a published contract", and the 2026-11-23 Decision Log entry's clause
  that the output keeps its additive rule: the JSON result shape now follows the same version-0 contract. The exit codes
  keep their rule. "Spec limits and strict
  decoding": new caps for a choice's label, value, and detail. UTERM-022 is implemented and frozen, so it gets only
  "Superseded in part by UTERM-084" markers and a Decision Log entry, once this proposal is accepted.
- UTERM-056 (deferred) — its rule that an added form spec key is a new ScriptWire version applies only once ScriptWire
  is declared stable. Until then the form spec follows "The form spec is a version-0 contract".

## ADR Deviations

None.

## Summary

A form choice becomes an object with a value, a label, and a detail. The label is what the user sees, the value is what
the program gets back, and the detail is a line under the label. `multi` questions gain a free-text `other`, as
`choice` has. Four question types join the form spec: `email`, `url`, `date`, and `date-time`, with native
pickers for the two dates. The form spec becomes a version-0 contract, so these breaking changes land in place.

## Motivation

Two ideas in `spec/ideas.md` would show Claude Code's questions in the Questions pane: "Claude Code: AskUserQuestion as
a Questions form" and "Claude Code: MCP elicitation as a Questions form". The hooks they need are documented. Both are
blocked because a form cannot show what Claude Code shows.

- AskUserQuestion gives each option a `label` and a `description`. The description is how Claude explains the choice.
  A form choice is one bare string (`QuestionForm/FormSpec.swift:95`), so the description has no place.
- AskUserQuestion always offers "Other", on multi-select questions too. `multi` has no `other`
  (`QuestionForm/FormSpec.swift:96`).
- MCP elicitation's titled enums give each option a `const` value and a `title`, through `oneOf` for single select and
  `anyOf` under `items` for multi select. A form choice's text is both what the user sees and what the program gets
  back, so it cannot show the title and return the value.
- MCP elicitation's string properties may carry a `format` of `email`, `uri`, `date`, or `date-time`. The form spec
  has no such types. A date would be typed as text against a pattern, with no picker. See "Requested Schema" in
  https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation.

A choice's text is its identity everywhere today: the reader's duplicate check
(`QuestionForm/FormSpecReader.swift:312`), the checker (`QuestionForm/FormChecker.swift:34`), defaults
(`QuestionsApplet/FieldWidget.swift:405`), answers (`QuestionsApplet/FieldWidget.swift:530`, `:714`), the resolved
tab's text (`QuestionsApplet/AnswerText.swift:15`), the result budget (`QuestionForm/FormSpecReader.swift:536`), and the
pop-up's item titles (`QuestionsApplet/FieldWidget.swift:486`). Splitting label from value touches each of them.

The Claude Code hooks themselves are not part of this proposal. They stay ideas until this lands.

## Design Decisions (Settled)

### The form spec is a version-0 contract

Decision: the form spec, and the answers it produces, are a version-0 contract. A breaking change lands in place. A spec
written for an older uniterm is read with its old meaning or refused with an error that names the field, never read
under a new meaning. This supersedes in part UTERM-022's rule that new keys are additive, from its Risks entries
"The form spec becomes a published contract" and "`uniterm ask`'s output and exit codes become a published contract".
The exit codes keep UTERM-022's rule: a new outcome takes a new code.

Rationale: ADR-13 C1 covers only a wire's protocol, and leaves a contract the wire carries to its own rule (ADR-13 P4).
The form spec is such a carried contract, and UTERM-022's rule allowed only additions. The project keeps external
versions at 0 so that breaking changes can land while a shape settles, and the form spec has not settled.

**Decided by:** user, 2026-12-21

### Every choice is an object

Decision: each entry of a `choice` or `multi` question's `choices` is an object, `{value, label, detail}`.

- `value` is required. It is what an answer and a `default` name.
- `label` is what the user sees. It defaults to `value`, so the smallest entry is `{"value": "Red"}`.
- `detail` is optional text shown under the label.
- A string entry is refused with a spec error that names the field. A bare string is not read as a value, a label, or
  both.

Rationale: one shape gives the reader, the docs, and every widget one form to handle, and nothing reads a string two
ways. The change breaks every spec with string choices, which "The form spec is a version-0 contract" allows.

**Decided by:** user, 2026-12-21

### Values and labels are unique within a question

Decision: no two choices of one question share a value, and no two share a label.

Rationale: an answer names a value, so two equal values could not be told apart. An AppKit pop-up merges items with the
same title, so two equal labels would show as one choice.

**Decided by:** user, 2026-12-21

### Four new question types

Decision: `email`, `url`, `date`, and `date-time` are question types, each with its own widget.

- The names follow uniterm's own scheme, not another system's: a plain word where one fits, as `color` and `file` are,
  kebab-case for two words, as `open-form` and `ask-user` are, and "URL" as the scripting API says it.
- uniterm picks each type's widget, per UTERM-022 "Questions and answer types". `date` and `date-time` get native
  pickers.

**Decided by:** user, 2026-12-21

### Date and date-time answers

Decision: a `date` answer is `YYYY-MM-DD`. A `date-time` answer is RFC 3339 with the user's local offset, such as
`2026-12-21T15:11:00-08:00`.

Rationale: the offset keeps the wall-clock time the user picked, and the instant stays exact. MCP's `date-time` format
requires an offset, so the answer is valid there unchanged.

**Decided by:** user, 2026-12-21

### `multi` takes `other`

Decision: a `multi` question may set `other: true`, which adds a free-text entry beside its choices, as `choice` has.

Rationale: Claude Code offers "Other" on every AskUserQuestion question, multi-select included. Without it, a
multi-select question cannot be shown in full.

**Decided by:** user, 2026-12-21

### A resolved tab shows labels

Decision: once a form is answered, its tab shows the chosen choices' labels, not their values.

Rationale: the tab is for the user, who saw the labels. The values are for the program.

**Decided by:** user, 2026-12-21

### Version skew

Decision: the change lands in place, under "The form spec is a version-0 contract". No version moves.

- An older uniterm reading a newer spec refuses it. Its strict reader (`QuestionForm/FormSpecReader.swift:5`) refuses
  a choice object as not a string, `other` on `multi` as a key that does not apply, and each new type as unknown. It
  never misreads them.
- A newer uniterm reading an older spec refuses its string choices, per "Every choice is an object". The error names
  the field.
- The bundled `uniterm` command and the app come from one build, so `uniterm ask choose` and the app always agree.
- A shell script that calls `uniterm ask choose`, or a Janet script that calls `ask-choose`, is built apart from
  uniterm. Its arguments stay valid: the shorthand turns each positional choice into `{value: s}`. The answer it prints
  for the same arguments must not change meaning. A constraint on "How an answer marks the free text" follows.
- The form spec travels over ScriptWire as opaque JSON (`ScriptWire/ScriptProtocol.swift:511`), so no ScriptWire
  message changes.
- Forms are never persisted, so no stored format changes.

**Decided by:** user, 2026-12-21

## Design Decisions (Open)

### Where a choice's detail shows

A `multi` question always shows checkboxes, in a scroll box past 8 (`QuestionsApplet/FieldWidget.swift:634`), so its
details sit under each checkbox. A `choice` question shows radios up to 5 entries, `other` included, and a pop-up past
that (`QuestionsApplet/FieldWidget.swift:372`). The count is not part of the contract. The question is the pop-up.

- Each pop-up item shows its detail as a native subtitle, `NSMenuItem.subtitle`, from macOS 14.4. The package targets
  macOS 26 (`Package.swift:18`). The selected choice's detail also shows under the closed pop-up, and changes with the
  selection.
- Each pop-up item shows its detail as a native subtitle, and the closed pop-up shows nothing more. Leaves undone: once
  the menu closes, the user no longer sees the chosen choice's detail.
- The pop-up shows only the selected choice's detail under it. Leaves undone: the user sees no detail before choosing.
- Any `choice` with a detail on any choice shows radios, whatever the count. No scroll box holds radios today, so 64
  detailed radios grow the form without bound.
- An attributed title on each pop-up item, which draws the detail in uniterm's own style instead of the native
  subtitle.

### How an answer marks the free text

Today a `choice` answer with `other` is plain text, and the checker treats any text that is not a choice as the free
text (`QuestionForm/FormChecker.swift:34`). With values and labels apart, a free text equal to a value cannot be told
from that value. `multi` with `other` has the same problem inside its list.

Constraints: the shorthands' `uniterm ask choose --other` and Janet `ask-choose :other` must keep printing the plain
text they print today, per "Version skew". The rule must also say whether the free text counts toward `minItems` and
`maxItems`, whether a `multi` default may hold free text, and how the result budget counts it
(`QuestionForm/FormSpec.swift:182`, `QuestionForm/FormSpecReader.swift:536`). Whichever shape wins is what programs then
parse. Changing it again is another breaking change.

- The answer stays plain. The checker refuses a free text equal to any value or label, with an error that says to pick
  that choice instead. This keeps the existing `choice` convention, and the shorthands' output.
- The answer carries the free text apart: `{"other": "text"}` in place of a value for `choice`, and as one entry of
  the list for `multi`. The shorthands then unwrap it to keep their plain output.
- `multi` with `other` answers `{"values": [...], "other": "text"}`, and `choice` stays plain with the refusal above.

### What the `email` and `url` checks accept

- `email`: RFC 5321's `Mailbox` rule. JSON Schema's `email` format, which MCP's `format` follows, is defined by it.
  Leaves undone: internationalized addresses, which JSON Schema puts under `idn-email`.
- `email`: the HTML standard's "valid email address" rule, which browsers use for `<input type=email>`. It refuses
  some addresses RFC 5321 allows, such as quoted local parts. Leaves undone: internationalized addresses.
- `email`: RFC 5322's `addr-spec`. It accepts addresses most mail servers refuse.
- `url`: any absolute URL with a scheme, as RFC 3986 defines it. This matches MCP's `uri` format.
- `url`: `http` and `https` only. An MCP `uri` with another scheme cannot be asked.
- Adds scope: `url` takes a `schemes` key that lists the schemes it accepts. No caller named so far needs it.

### Which validation keys `email` and `url` take, and their answer caps

MCP lets a `format` string carry `minLength` and `maxLength`. Each new type also needs an answer cap for the result
budget (`QuestionForm/FormSpec.swift:164`).

- `minLength`, `maxLength`, and `pattern`, as `string` takes. `email` caps its answer at 254 bytes, RFC 5321's path
  limit. `url` caps its answer at `string`'s 1024 bytes.
- `minLength` and `maxLength` only. A `pattern` on a type that already checks its own grammar is refused.
- None. An MCP property with a length bound falls back to Claude Code's own dialog.

### Whether dates take `minimum` and `maximum`

- No addition. A date has no bounds. MCP's `date` and `date-time` formats define none.
- Adds scope: `minimum` and `maximum` on `date` and `date-time`, written in the answer's own format. The picker
  then limits its range.

### Whether `uniterm ask` and Janet get shorthands for the new types

- No addition. A program asks for the new types through `uniterm ask form` and `uniterm/ask`.
- Adds scope: `uniterm ask email`, `url`, `date`, and `date-time`, and Janet `ask-email`, `ask-url`, `ask-date`,
  and `ask-date-time`, beside the existing shorthands.

### Caps on a choice's label, value, and detail

The whole spec is capped at 32 KiB (`ScriptWire/ScriptProtocol.swift:103`), and a question holds at most 64 choices
(`QuestionForm/FormLimits.swift:32`). A choice is capped at 256 bytes today (`QuestionForm/FormLimits.swift:35`). Under
every option below, a question of 64 choices at full size passes the 32 KiB cap: 64 × (256 + 256 + 256) is 49,152
bytes. The reader refuses such a spec cleanly, as it refuses any spec over the cap.

- Label and value 256 bytes each, detail 500 bytes, as question text is. A spec at full size is refused.
- Label and value 256 bytes each, detail 256 bytes. A spec at full size is refused.
- Label and value 256 bytes each, detail 2000 bytes, as a question's detail is. A spec at full size is refused.
- Caps derived from the budget, so that one question of 64 choices at full size fits in 32 KiB with room for the rest
  of the form. The caps then fall below 256 bytes.

### How precise a date-time answer is

- To the minute, with seconds written as `00`. Most pickers show no seconds. Leaves undone: a `default` with seconds
  or fractional seconds must be refused or rounded, and the option must say which, so nothing is lost silently.
- To the second. The picker shows seconds. A `default` with fractional seconds still needs the same rule.

## Risks

- **Every script that uses `choices` breaks** — likelihood: high, impact: low. Accepted: "The form spec is a version-0
  contract" allows it. A refused spec names the field and says choices are objects. `uniterm ask choose`, the Janet
  helpers, and the fixtures move in the same milestone.
- **The Claude Code hooks do not work as documented** — likelihood: low, impact: medium. The motivation rests on
  AskUserQuestion's `updatedInput.answers` and the `Elicitation` hook's output, read from the docs and not yet run.
  Mitigation: M1's first check captures a real hook input for each and records it before the form work starts. Choice
  details and values still serve scripts if the hooks fail, so the work is not wasted.
- **The free-text answer shape is hard to change once programs parse it** — likelihood: medium, impact: low. Mitigation:
  the open question settles it before M1, and its options keep the shorthands' output plain. A later change is another
  breaking change under the version-0 contract.
- **A date-time near a daylight-saving change gets the wrong offset** — likelihood: low, impact: medium. Mitigation: the
  offset comes from the user's time zone for the chosen instant, not for now, and a test pins a time on each side of a
  change.
- **A question of many detailed choices passes the spec's size cap** — likelihood: low, impact: low. Accepted: the
  reader refuses such a spec with an error, as it does any spec over the cap, and the caps question weighs this.
- **uniterm's `email` or `url` check disagrees with an MCP server's check** — likelihood: medium, impact: low. Accepted:
  the server still checks what it gets, and refuses with its own error. The Claude Code hook can fall back to Claude
  Code's own dialog.

## Milestones

### M1: Choices are objects, and `multi` takes `other`

**Status:** NOT STARTED

- A real AskUserQuestion `PreToolUse` hook input and a real `Elicitation` hook input are captured, and the As built
  block records them, before the form work starts
- UTERM-022 carries "Superseded in part by UTERM-084; see Decision Log" markers on "Questions and answer types", "Spec
  limits and strict decoding", and its Risks entries "The form spec becomes a published contract" and "`uniterm ask`'s
  output and exit codes become a published contract", with a matching Decision Log entry that also names the output
  clause of its 2026-11-23 entry as superseded in part
- The reader accepts choice objects and refuses a string entry, a missing `value`, a repeated value, a repeated label,
  and an unknown key, each with an error that names the field
- A `default` names values, and the reader refuses a default that names no value
- Each answer names values, for `choice` and `multi`, with and without `other`, in the form the open question settles
- The free text's count toward `minItems` and `maxItems`, and its share of the result budget, follow the open
  question's rule, and a test pins each
- Radios, checkboxes, and the pop-up show labels, and each choice's detail shows where the open question settles
- A label equal to the pop-up's placeholder or its Other item keeps its own item, and a test pins it
- VoiceOver reads each choice's detail with its choice
- A `multi` with more than 8 choices that carry details shows every choice and its detail inside its scroll box
- A `multi` question with `other` takes a free-text entry, and its answer carries it
- A resolved tab shows the chosen labels
- `uniterm ask choose --multiple --other` and Janet `ask-choose :multiple :other` are accepted, and their usage text and
  docstring say so
- `uniterm ask choose --other` and Janet `ask-choose :other` print the same plain answer they print today
- `uniterm ask choose`, Janet `ask-choose`, the `ask` docstring, the `uniterm ask` usage text, and every fixture use
  choice objects
- `QuestionFormTests`, `QuestionsAppletTests`, `ScriptRuntimeTests`, and `ScriptHostTests` pass, and the UI classes
  `QuestionsUITests` and `QuestionsWireUITests` pass

### M2: The `email` and `url` types

**Status:** NOT STARTED

- The reader accepts `email` and `url` questions, with `default`, `placeholder`, and the keys the open question
  allows, and refuses the rest
- Each type has the fixed answer cap the settled open question records, whichever keys it allows, and a test pins it
  and the result budget's count of it
- The checker accepts and refuses addresses and URLs by the rule the open question settles, with a table of cases from
  that rule's own examples
- `QuestionsUITests` answers each type and reads back its answer

### M3: The `date` and `date-time` types

**Status:** NOT STARTED

- A `date` question shows a native date picker and answers `YYYY-MM-DD`
- A `date-time` question shows a native date and time picker and answers RFC 3339 with the user's local offset
- An optional date question with no default answers `null` until the user picks a date, and a Clear control returns it
  to `null`. A required one with no default blocks a validating button until the user picks
- Answers use the Gregorian calendar and a POSIX locale, whatever calendar and locale the user has set
- A `date` default reads as a local calendar date, and a `date-time` default in any offset keeps its instant
- A test with an injected time zone answers a time on each side of a daylight-saving change with the right offset. The
  time zone reaches the widget through a seam the test can set
- The reader refuses a malformed `default` for each type, with an error that names the field
- A resolved tab shows a date in the user's own format
- Return and Escape keep UTERM-022's rules while a picker is open
- `QuestionsUITests` answers each type and reads back its answer

### M4: The user's checks

**Status:** NOT STARTED

- The user reviews screenshots of choice details, `multi` with `other`, and the four new types, in light and dark,
  and confirms the layout

## Decision Log

- 2026-12-21: Drafted from the two Claude Code ideas in `spec/ideas.md`, whose research showed the form spec could not
  show AskUserQuestion's option descriptions or MCP's titled enums and formats. The user chose choice objects over
  strings or objects, new types over a `format` key, and date-time answers with the local offset. The user approved
  the type names, unique values and labels, labels on a resolved tab, and the version skew in the outline.
- 2026-12-21 (addition): the user added `other` on `multi`, beyond the first three asks, so a multi-select
  AskUserQuestion can be shown in full.
- 2026-12-21: The draft's first reason for choice objects was wrong. It said the form spec was at version 0 under
  ADR-13 C1. C1 covers only a wire's protocol, and the form spec's own rule, from UTERM-022's Risks, allowed only
  additive keys. Asked again with the corrected fact, the user kept choice objects and made the form spec a version-0
  contract. UTERM-022 is implemented and frozen, so this proposal supersedes that rule in part instead of amending it.
- 2026-12-21: The critique's full pass found the caps question's size claim wrong, a missing open question on the new
  types' keys and answer caps, the shorthands' output under the free-text shapes, and wrong citations. Each is fixed
  above. Its implementation findings are checks on M1 and M3. A re-check found that UTERM-022's `uniterm ask` output
  rule was not superseded, so the version-0 decision now names it. The closing re-check converged, after three passes.

## References

- UTERM-022 "Risks", "`uniterm ask`'s output and exit codes become a published contract": its output clause, which this
  proposal also supersedes in part
- https://code.claude.com/docs/en/hooks, "AskUserQuestion" and "Elicitation"
- https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation, "Requested Schema"
- ADR-13: C1 relaxes a version-0 wire's protocol, and P4 leaves a carried contract to its own rule
- UTERM-022 "Risks", "The form spec becomes a published contract": the additive rule this proposal supersedes in part
