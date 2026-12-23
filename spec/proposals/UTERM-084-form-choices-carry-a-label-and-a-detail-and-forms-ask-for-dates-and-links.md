# UTERM-084: Form Choices Carry a Label and a Detail, and Forms Ask for Email, URL, Date, and Date-Time

**Status:** implemented
**Created:** 2026-12-21
**Updated:** 2026-12-22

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

Decision: the free text travels apart from the values, as `{"other": "text"}`.

- A `choice` answer is a value, or `{"other": "text"}`.
- A `multi` answer is a list of values that holds at most one `{"other": "text"}` entry. That entry counts as one
  entry toward `minItems` and `maxItems`.
- A `default` takes the answer's shape. When `other` is set, a `choice` default may be `{"other": "text"}`, and a
  `multi` default may hold one such entry. A plain default that names no value is refused with an error that names the
  field.
- The checker refuses a free text equal to a choice's label, with an error that names that choice. A button that does
  not validate submits unchecked, so it sends such a text as typed, in its `{"other": …}` record.
- The result budget counts the `{"other": …}` record at the Other cap of 256 bytes, with its key.
- The shorthands `uniterm ask choose` and Janet `ask-choose` unwrap the record, so they print the plain text they
  print today, with and without `--json`. A `--multiple --other` answer prints the free text as one of its lines.
  One input changed: a typed answer equal to a choice is refused, so the user picks that choice.
- The `multi` widget puts the free text after the values, also when the default lists it first. A checked Other with no
  text sends nothing and counts toward no cap. While the checked choices fill `maxItems`, its field takes no input until
  one is unchecked.

Amended 2026-12-22; see Decision Log.

Rationale: the answer's shape alone tells a free text from a value, so a program needs no membership check to read it.
A plain answer would have to refuse a free text equal to a value. Values sit behind labels the user sees, so the user
would be refused for text they had no way to know was taken. A plain default that names no value would load as free
text, so a typo in a default would go unnoticed. Mapping an equal free text to its choice would hand the program a
choice the user never picked.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Where a choice's detail shows

A `multi` question always shows checkboxes, in a scroll box past 8 (`QuestionsApplet/FieldWidget.swift:674`), so its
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

Decision: each pop-up item shows its detail as a native subtitle, `NSMenuItem.subtitle`. The selected choice's detail
also shows under the closed pop-up, and changes with the selection. That line is empty while the placeholder or Other is
selected, and keeps its place, so the fields below do not move. A question with no detail on any choice has no line.
Radios and checkboxes show each detail under its choice. One with a detail takes "label, detail" as its accessibility
title. The Other checkbox of a `multi` sits below the scroll box. Amended 2026-12-22; see Decision Log.

The pop-up rests on two facts not yet checked: that a subtitle renders inside an `NSPopUpButton`'s menu, and that
VoiceOver reads it. M1 probes both before the widget work. If either fails, a `choice` past the radio limit shows its
radios, with their details, in a scroll box, the way `multi` shows its checkboxes past 8.

Rationale: the user reads every detail before choosing, and still sees the chosen one after the menu closes. Showing
only the selected detail would have the user choose blind. A subtitle with nothing under the closed pop-up hides the
detail of the choice the user made. Radios for every detailed `choice` would grow the form without bound. An attributed
title replaces the native drawing and gains nothing over the subtitle.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Caps on a choice's label, value, and detail

The whole spec is capped at 32 KiB (`ScriptWire/ScriptProtocol.swift:103`), and a question holds at most 64 choices
(`QuestionForm/FormLimits.swift:32`). A choice is capped at 256 bytes today (`QuestionForm/FormLimits.swift:35`). Under
every option but the last, a question of 64 choices at full size passes the 32 KiB cap: 64 × (256 + 256 + 256) is
49,152 bytes. The reader refuses such a spec cleanly, as it refuses any spec over the cap. Corrected 2026-12-21; see
Decision Log.

- Label and value 256 bytes each, detail 500 bytes, as question text is. A spec at full size is refused.
- Label and value 256 bytes each, detail 256 bytes. A spec at full size is refused.
- Label and value 256 bytes each, detail 2000 bytes, as a question's detail is. A spec at full size is refused.
- Caps derived from the budget, so that one question of 64 choices at full size fits in 32 KiB with room for the rest
  of the form. The caps then fall below 256 bytes.

Decision: a choice's label and value are capped at 256 bytes each, and its detail at 500 bytes, as question text is.
The 32 KiB spec cap stays the bound on the whole spec.

Rationale: the field caps bound what one field may show, not the size of a spec. They have never been sized to fit the
spec cap. Today one `multi` of 64 choices at 256 bytes, with a 64-entry default, already passes 32 KiB, and the reader
refuses it cleanly. A detail is a line under its label, and 500 bytes matches the caps on other short prose: question
text is 500 bytes, and a list entry and a table value are 512. A cap can rise later without refusing a spec that read
before, and cannot fall without breaking one. Caps derived from the budget would fall below today's 256-byte choice cap
and refuse working specs. M1 records the lengths of real AskUserQuestion descriptions against the 500-byte cap.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### What the `email` and `url` checks accept

- `email`: RFC 5321's `Mailbox` rule. JSON Schema's `email` format, which MCP's `format` follows, is defined by it.
  Leaves undone: internationalized addresses, which JSON Schema puts under `idn-email`.
- `email`: the HTML standard's "valid email address" rule, which browsers use for `<input type=email>`. It refuses
  some addresses RFC 5321 allows, such as quoted local parts. Leaves undone: internationalized addresses.
- `email`: RFC 5322's `addr-spec`. It accepts addresses most mail servers refuse.
- `url`: any absolute URL with a scheme, as RFC 3986 defines it. This matches MCP's `uri` format.
- `url`: `http` and `https` only. An MCP `uri` with another scheme cannot be asked.
- Adds scope: `url` takes a `schemes` key that lists the schemes it accepts. No caller named so far needs it.

Decision: `email` accepts RFC 5321's `Mailbox`. `url` accepts RFC 3986's `URI`: a scheme is required, and a
fragment is allowed.

- `email` accepts what JSON Schema's `email` format names, quoted local parts and address literals included. Leaves
  undone: internationalized addresses, which JSON Schema puts under `idn-email`.
- `url` accepts what JSON Schema's `uri` format names. RFC 3986's `absolute-URI` would refuse a fragment, such as
  `https://example.com/doc#s2`, which an MCP server accepts. Leaves undone: IRIs with raw non-ASCII text, which JSON
  Schema puts under `iri`.
- `url` takes no `schemes` key.
- An address literal tagged `IPv6` must hold an IPv6 address. Any other tag follows RFC 5321's rule for a general
  address literal. A quoted local part's quotes count toward its 64 octets.
- Neither check trims. A space before or after is refused, with a message of its own that stands in for the grammar's.

Amended 2026-12-22; see Decision Log.

Rationale: uniterm then accepts what the MCP server checks against, which shrinks the risk that the two disagree. The
HTML rule disagrees with RFC 5321 both ways: it accepts consecutive dots in a local part, and refuses quoted local parts.
RFC 5322 accepts more than the server's format. `http` and `https` alone would refuse an MCP `uri` with another
scheme. No caller needs a scheme list.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### How precise a date-time answer is

- To the minute, with seconds written as `00`. Most pickers show no seconds. Leaves undone: a `default` with seconds
  or fractional seconds must be refused or rounded, and the option must say which, so nothing is lost silently.
- To the second. The picker shows seconds. A `default` with fractional seconds still needs the same rule.
- Added by the review: the picker shows minutes. A time the user picks answers with seconds written as `00`. An
  untouched `default` answers its own instant exactly, seconds and fraction as written, in the user's local offset.

Decision: the picker shows hours and minutes. Once the user edits the date or the time, the answer is to the minute,
with seconds written as `00`. An untouched `default` answers its own instant exactly, with its seconds and fraction as
written, moved to the user's local offset. A `default` that names a leap second is refused with an error that names the
field.

- The time zone, calendar, and locale are the ones set when the form opens. An offset with seconds, as before standard
  time zones, is written rounded to the minute, and UTC is written `+00:00`.
- A `date` names a day in no time zone. Its picker runs in UTC, and the form's zone only finds today for Choose.
- A `default` outside 0000-01-02T00:00:00Z to 9999-12-30T23:59:59Z is refused, whatever the user's time zone, so a spec
  reads the same for every user.
- Every system calendar with the Gregorian months is Julian before 1582-10-15, the Buddhist, Japanese, and Republic of
  China calendars included. A user of one gets, for a date before then, the month and day the picker shows, in the year
  that calendar's year stands for. A user of a calendar with months of its own gets the Gregorian date of the day shown.
- A time the clock skips at a daylight-saving change cannot be answered. Typed or stepped up onto, it becomes the time
  as much later as the clock skipped, so 02:30 becomes 03:30. Stepped down onto, it becomes the earlier one, 01:30.
- A resolved tab shows a medium date, with a short time for a `date-time`, or a medium time when its seconds or fraction
  are not zero. The time is at the answer's own offset, and no offset is printed.
- Exception: a `default` on 1582-10-05 to 1582-10-14 shows ten days later, since the system's calendar has no such
  label. Untouched, it still answers as written.
- Exception: a `default` in year 0000 shows as year 1 in the picker, which names no era. Untouched, it answers as
  written. Typing a year there gives that year of the common era.

Amended 2026-12-22; see Decision Log.

Rationale: RFC 3339 requires seconds in every time, and a default made from "now" almost always carries nonzero seconds,
often with a fraction, as JavaScript's `toISOString()` always writes milliseconds. Refusing such a default would refuse
ordinary specs. Rounding it would change the program's own value, against M3's rule that a default keeps its instant. A
`number` default already answers its own literal unchanged. A seconds field in the picker serves no named caller.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Whether dates take `minimum` and `maximum`

- No addition. A date has no bounds. MCP's `date` and `date-time` formats define none.
- Adds scope: `minimum` and `maximum` on `date` and `date-time`, written in the answer's own format. The picker
  then limits its range.

Decision: no addition. `date` and `date-time` take no bound keys. A `minimum` or `maximum` on a date question is
refused when the spec is read, as any key a type does not take is.

Leaves undone: a script that needs a bounded date checks the answer after the form returns. The user then gets no limit
in the picker. They submit, the form closes, and a second form asks again. The script must pass the rest of the form's
answers back as defaults, or lose them.

Rationale: no caller the proposal names sends a date bound. AskUserQuestion has no date questions, MCP's string schema
carries only `minLength`, `maxLength`, and `format`, and no script or idea asks for one. The reader refuses the
keys today, so a later uniterm that accepts them breaks no spec that reads now.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Which validation keys `email` and `url` take, and their answer caps

MCP lets a `format` string carry `minLength` and `maxLength`. Each new type also needs an answer cap for the result
budget (`QuestionForm/FormSpec.swift:164`).

- `minLength`, `maxLength`, and `pattern`, as `string` takes. `email` caps its answer at 254 bytes, RFC 5321's path
  limit. `url` caps its answer at `string`'s 1024 bytes.
- `minLength` and `maxLength` only. A `pattern` on a type that already checks its own grammar is refused.
- None. An MCP property with a length bound falls back to Claude Code's own dialog.
- Added by the review: `minLength` and `maxLength` only, with `pattern` refused. `email` caps its answer at 1024
  bytes, as `string` does, and its grammar check holds RFC 5321's length limits. `url` caps its answer at 4096 bytes,
  and its widget holds input past the cap, so the checker refuses an over-long URL instead of the widget cutting it.

Decision: `email` and `url` take `minLength` and `maxLength`, and no `pattern`.

- A `pattern` on either type is refused with an error that names the field and points to a `string` question with a
  `pattern`. No type with a grammar of its own takes one today.
- `email` caps its answer at 1024 bytes. A `maxLength` lowers neither this cap nor `url`'s, unlike `string`'s, so no
  field cuts an answer to one. Its grammar check holds RFC 5321's length limits: a local part of at most 64 octets, and
  an address of at most 254. A pasted address of 255 bytes or more is refused, not cut to another valid address. Its
  `maxLength` takes `string`'s limit of 1024, so a schema's common `maxLength` of 320 reads. A `minLength` above 254,
  which no address could meet, is refused.
- `url`'s length keys read up to 4096, its cap.
- A `default` that fails its type's grammar or cap is refused when the spec is read. An empty one is allowed, and
  counts as unanswered.
- Both fields keep their text as typed. Text replacement, spelling correction, smart quotes and dashes, link and data
  detection, completion, prediction, and smart paste are off in them. Other fields keep the user's settings.
- `url` caps its answer at 4096 bytes, the most the reply encoder carries in one string. Its widget holds input past
  that cap, up to the 32 KiB of the spec cap, so a longer paste stays whole and the checker refuses it as too long. An
  edit that would take the field past 32 KiB is refused whole, and a notice says so. An input method's composition that
  ends past it is taken back whole. An edit that shortens a field already past the limit is taken. VoiceOver reads the
  notice at high priority. The notice clears on the next edit the field takes, and keeps its place, so the fields below
  do not move as the user types.
- A button that does not validate sends `null` for an `email` or `url` answer that fails its grammar or its cap,
  as it sends `null` for a `color` that does not read. One that fails only `minLength` or `maxLength` is sent as typed.

Amended 2026-12-22; see Decision Log.

Rationale: an address or URL cut at a cap can still pass its grammar check, so the program would get a different
address or a URL with a broken query, and nothing would say so. Refusing over-long input, and sending `null` for it
past a button that does not validate, means no paste is ever turned into another valid value. MCP's string schema
carries `minLength` and `maxLength`, so leaving them out would refuse those properties.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Whether `uniterm ask` and Janet get shorthands for the new types

- No addition. A program asks for the new types through `uniterm ask form` and `uniterm/ask`.
- Adds scope: `uniterm ask email`, `url`, `date`, and `date-time`, and Janet `ask-email`, `ask-url`, `ask-date`,
  and `ask-date-time`, beside the existing shorthands.

Decision: no addition. A program asks for `email`, `url`, `date`, and `date-time` through `uniterm ask form` and
Janet `uniterm/ask`.

Leaves undone: a shell script that wants one address, URL, or date writes a JSON spec and reads `.answers.<id>` itself,
as it does today for `boolean` and multiline `text`. `jq`, at `/usr/bin/jq` on the macOS versions the package
targets, builds and reads that JSON without hand quoting.

Rationale: the shorthands have never covered every type, so a type without one follows the convention. The two Claude
Code hooks build whole specs through `uniterm ask form`, and no other caller is named. Each shorthand would add a
public command or helper whose flags this proposal has not settled.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

## Design Decisions (Open)

None.

## Risks

- **Every script that uses `choices` breaks** — likelihood: high, impact: low. Accepted: "The form spec is a version-0
  contract" allows it. A refused spec names the field and says choices are objects. `uniterm ask choose`, the Janet
  helpers, and the fixtures move in the same milestone.
- **The Claude Code hooks do not work as documented** — likelihood: low, impact: medium. The motivation rests on
  AskUserQuestion's `updatedInput.answers` and the `Elicitation` hook's output, read from the docs and not yet run.
  Mitigation: M1's first check captures a real hook input for each and records it before the form work starts. Choice
  details and values still serve scripts if the hooks fail, so the work is not wasted.
- **The free-text answer shape is hard to change once programs parse it** — likelihood: medium, impact: low. Mitigation:
  "How an answer marks the free text" settles it before M1, and the shorthands unwrap it to keep their output plain. A later change is another
  breaking change under the version-0 contract.
- **A date-time near a daylight-saving change gets the wrong offset** — likelihood: low, impact: medium. Mitigation: the
  offset comes from the user's time zone for the chosen instant, not for now, and a test pins a time on each side of a
  change.
- **A question of many detailed choices passes the spec's size cap** — likelihood: low, impact: low. Accepted: the
  reader refuses such a spec with an error, as it does any spec over the cap. The field caps have never been sized to
  the spec cap, per "Caps on a choice's label, value, and detail".
- **A native subtitle does not render in a pop-up's menu, or VoiceOver does not read it** — likelihood: medium, impact:
  low. The likelihood is the higher rating, since nothing has checked it yet. Mitigation: M1 probes both before the
  widget work, and a failed probe gives a detailed `choice` past the radio limit its radios in a scroll box, as
  "Where a choice's detail shows" records.
- **uniterm's `email` or `url` check disagrees with an MCP server's check** — likelihood: medium, impact: low. Accepted:
  the server still checks what it gets, and refuses with its own error. The Claude Code hook can fall back to Claude
  Code's own dialog.

## Milestones

### M1: Choices are objects, and `multi` takes `other`

**Status:** DONE

- A real AskUserQuestion `PreToolUse` hook input and a real `Elicitation` hook input are captured, and the As built
  block records them, before the form work starts
- UTERM-022 carries "Superseded in part by UTERM-084; see Decision Log" markers on "Questions and answer types", "Spec
  limits and strict decoding", and its Risks entries "The form spec becomes a published contract" and "`uniterm ask`'s
  output and exit codes become a published contract", with a matching Decision Log entry that also names the output
  clause of its 2026-11-23 entry as superseded in part
- The capture records the length of each AskUserQuestion option description, against a choice detail's 500-byte cap
- A probe shows whether a native subtitle renders in a pop-up's menu and whether VoiceOver reads it, and the As built
  block records both before the widget work. A failed probe gives a `choice` past the radio limit, with a detail on
  any choice, its radios and their details in a scroll box. One with no detail stays a pop-up
- The reader accepts choice objects and refuses a string entry, a missing `value`, a repeated value, a repeated label,
  an unknown key, a label or value over 256 bytes, a detail over 500 bytes, and an empty `label` or `detail`, each with
  an error that names the field
- A `default` names values, or holds `{"other": "text"}` when `other` is set, and the reader refuses a plain default
  that names no value and an `{"other": …}` default on a question without `other`
- Each answer names values, for `choice` and `multi`, with and without `other`, and carries a free text as
  `{"other": "text"}`, at most once in a `multi` list
- The free text counts as one entry toward `minItems` and `maxItems`, and the result budget counts it at the Other cap
  with its key, and a test pins each
- A `multi` with `other` and no `maxItems` takes as many entries as it has choices plus one. A test checks every choice,
  types a free text, and gets every entry back, and the result budget's worst case counts all of them
- A valid `{"other": …}` default shows in the Other field for `choice` and `multi`, and an `{"other": …}` default equal
  to a label is refused when the spec is read
- The checker refuses a free text equal to a choice's label, with an error that names that choice
- Radios, checkboxes, and the pop-up show labels. Each choice's detail shows under its radio or checkbox, as a pop-up
  item's subtitle, and under the closed pop-up for the selected choice
- The line under the closed pop-up is empty while the placeholder or Other is selected, and a test pins it
- A label equal to the pop-up's placeholder or its Other item keeps its own item, and a test pins it
- VoiceOver reads each choice's detail with its choice
- A `multi` with more than 8 choices that carry details shows every choice and its detail inside its scroll box
- A `multi` question with `other` takes a free-text entry, and its answer carries it
- A resolved tab shows the chosen labels
- `uniterm ask choose --multiple --other` and Janet `ask-choose :multiple :other` are accepted, and their usage text and
  docstring say so
- `uniterm ask choose --other`, with and without `--json`, and Janet `ask-choose :other` print the same answer they
  print today, and a `--multiple --other` answer prints its free text as one plain line
- `uniterm ask choose`, Janet `ask-choose`, the `ask` docstring, the `uniterm ask` usage text, and every fixture use
  choice objects
- `QuestionFormTests`, `QuestionsAppletTests`, `ScriptRuntimeTests`, and `ScriptHostTests` pass, and the UI classes
  `QuestionsUITests` and `QuestionsWireUITests` pass

**As built:**

- Both hook inputs came from Claude Code 2.1.355 in print mode, with a scratch settings file, a scratch MCP server, and
  an empty working directory. The session ID, transcript path, working directory, prompt ID, and tool use ID are
  removed below. Print mode offers AskUserQuestion only when the run has a permission prompt tool. The model and MCP
  server names are the scratch run's own. The hooks' outputs were not run.
- The longest AskUserQuestion option description of the twelve captured is 132 bytes, under the 500-byte detail cap.
  By question, in bytes: 132, 118, 119, 111; 77, 100, 97, 67; 88, 96, 84, 88. Labels run from 8 to 22 bytes.

  The `PreToolUse` input:

  ```json
  {
   "permission_mode": "default",
   "effort": {"level":"medium"},
   "model": "claude-sonnet-5-6",
   "context_window": {"context_window_size":1000000},
   "hook_event_name": "PreToolUse",
   "tool_name": "AskUserQuestion",
   "tool_input": {
    "questions": [
     {
      "question": "Where should your web service's cache live?",
      "header": "Cache store",
      "options": [
       {
        "label": "In-process memory",
        "description": "Fastest and no extra infrastructure, but each instance has its own copy, so instances can disagree and the cache empties on restart."
       },
       {
        "label": "Shared (Redis etc.)",
        "description": "All instances see the same data and it survives app restarts, but adds a network hop and a service to run and monitor."
       },
       {
        "label": "HTTP/CDN caching",
        "description": "Offloads requests before they reach your app, but only suits cacheable, mostly public responses, and purging is harder."
       },
       {
        "label": "Two-tier",
        "description": "Local memory in front of a shared store gives high speed and sharing, at the cost of more complex invalidation."
       }
      ],
      "multiSelect": false
     },
     {
      "question": "What do you want to cache in your web service? Select all that apply.",
      "header": "Cache targets",
      "options": [
       {
        "label": "Database query results",
        "description": "Cuts database load, but you must track which writes make which entries stale."
       },
       {
        "label": "Rendered responses",
        "description": "Saves the most work per hit, but personalized content risks leaking between users if keys are wrong."
       },
       {
        "label": "External API calls",
        "description": "Reduces latency, cost and rate-limit pressure, but you can't know when the upstream data changes."
       },
       {
        "label": "Expensive computations",
        "description": "Saves CPU, but only pays off if the same inputs recur often enough."
       }
      ],
      "multiSelect": true
     },
     {
      "question": "How stale can cached data in your web service be?",
      "header": "Freshness",
      "options": [
       {
        "label": "Expire by TTL",
        "description": "Simplest to build and reason about, but data can be out of date until the timer expires."
       },
       {
        "label": "Invalidate on write",
        "description": "Much fresher, but every write path must clear the right keys, and missed ones cause subtle bugs."
       },
       {
        "label": "Stale-while-revalidate",
        "description": "Responses stay fast while refreshing in the background, but some users get old data."
       },
       {
        "label": "Must be current",
        "description": "Requires write-through or version checks, adding complexity and reducing the speed gain."
       }
      ],
      "multiSelect": false
     }
    ]
   }
  }
  ```

  The `Elicitation` input:

  ```json
  {
   "hook_event_name": "Elicitation",
   "mcp_server_name": "cap",
   "message": "Please fill in your profile.",
   "mode": "form",
   "requested_schema": {
    "type": "object",
    "properties": {
     "color": {
      "type": "string",
      "title": "Color",
      "description": "Pick one",
      "oneOf": [{"const":"#ff0000","title":"Red"},{"const":"#00ff00","title":"Green"}],
      "default": "#ff0000"
     },
     "toppings": {
      "type": "array",
      "title": "Toppings",
      "description": "Pick several",
      "minItems": 1,
      "maxItems": 2,
      "items": {"anyOf":[{"const":"ch","title":"Cheese"},{"const":"ol","title":"Olives"}]}
     },
     "email": {"type":"string","title":"Email","format":"email"},
     "homepage": {"type":"string","title":"Homepage","format":"uri"},
     "birthday": {"type":"string","title":"Birthday","format":"date"},
     "meeting": {"type":"string","title":"Meeting time","format":"date-time"}
    },
    "required": ["color"]
   }
  }
  ```

- The probe ran before the widget work, in the UI test VM. A native subtitle renders under each item's title in an
  `NSPopUpButton` menu, and the closed pop-up shows the title alone. The accessibility tree exposes it: each menu
  item's title reads "title, subtitle", and the pop-up's value includes the subtitle. So the pop-up stays, and the
  scroll box of radios was not built.
- Hearing VoiceOver read a detail is left to the user, for the pop-up, the radios, and the checkboxes. The run proves
  rendering and accessibility exposure only.
- How a detail reaches accessibility, where the Other checkbox of a `multi` sits, what an empty checked Other counts
  for, and where the free text goes in an answer are in the two amended decisions and the Decision Log.
- Found and fixed along the way: a `choice` or `multi` question with no `choices` key trapped the reader. It is now
  refused, naming `choices`. The byte fuzzer could not reach it, so the fuzz tests now also drop whole keys.
- `ask choose --other` now refuses a free text equal to a choice. "How an answer marks the free text" is amended for
  that.

### M2: The `email` and `url` types

**Status:** DONE

- The reader accepts `email` and `url` questions, with `default`, `placeholder`, `minLength`, and `maxLength`, and
  refuses the rest. A refused `pattern` names the field and points to a `string` question with a `pattern`
- The reader accepts an `email` `maxLength` up to 1024 and refuses a `minLength` above 254
- `email` caps its answer at 1024 bytes and `url` at 4096, and a test pins each and the result budget's count of it
- The checker accepts and refuses addresses and URLs by RFC 5321's `Mailbox` and RFC 3986's `URI`, with a table of
  cases that includes a quoted local part, an address literal, an address past 254 bytes, a URL with a fragment, and a
  URL past 4096 bytes
- A URL with no scheme is refused with an error that says to include one, such as `https://`
- A URL pasted past 4096 bytes, and within the field's 32 KiB, stays whole in its field, and the checker refuses it
  as too long. Amended 2026-12-22; see Decision Log
- A button that does not validate sends `null` for an `email` or `url` answer that fails its grammar or its cap
- `QuestionsUITests` answers each type and reads back its answer

**As built:**

- Both checks are hand-written passes over the bytes, with no regular expression and no `URL(string:)`. The `url`
  check is RFC 3986's grammar and nothing more, so `https://`, `x:`, `example.com:8080/path`, and
  `http://256.256.256.256/` pass. The test tables list them as accepted.
- No DNS label length is checked. The only length limits are RFC 5321's 64 and 254.
- The result budget counts an `email` answer at 1024 bytes, though none past 254 is ever sent.
- The `url` field refuses an edit before taking it, so the text, the cursor, and undo stay as they were. An input
  method's composition is taken whole until it ends, so its marked text can pass 32 KiB while it is open. One that ends
  past the limit is then taken back. A change that is not an edit, such as one through accessibility, was not tried.
  The check still refuses anything past 4096 bytes.
- The system rewrote text typed into these fields before they had an editor of their own: `--` became a dash, and the
  stock `omw` replacement fired inside an address. A test pins both. Spelling correction and the other settings are
  pinned only as settings, since no test made them fire.
- How the two checks read address literals and spaces, how the caps hold, and what the fields do are in the two amended
  decisions and the Decision Log.
- A refused keyword on an `integer` question now says "an integer question" rather than "a integer question".
- Hearing VoiceOver read the notice when the `url` field refuses an edit is left to the user.

### M3: The `date` and `date-time` types

**Status:** DONE

- A `date` question shows a native date picker and answers `YYYY-MM-DD`
- A `date-time` question shows a native date and time picker and answers RFC 3339 with the user's local offset
- An optional date question with no default answers `null` until the user picks a date, and a Clear control returns it
  to `null`. A required one with no default blocks a validating button until the user picks
- Answers use the Gregorian calendar and a POSIX locale, whatever calendar and locale the user has set
- A `date` default reads as a local calendar date, and a `date-time` default in any offset keeps its instant
- An untouched `date-time` default answers its instant with its seconds and fraction as written, in the local offset,
  with no digit lost to a floating-point round trip
- An edit of the date or the time answers with seconds written as `00`, also when the picker started from the
  current time
- The reader refuses a `date-time` default that names a leap second, with an error that names the field
- The reader caps the length of a `date-time` default, and the result budget counts the longest answer it allows
- A year outside 0000 to 9999 cannot be picked, or is refused with a message
- A test with an injected time zone answers a time on each side of a daylight-saving change with the right offset. The
  time zone reaches the widget through a seam the test can set
- The reader refuses a malformed `default` for each type, with an error that names the field
- A resolved tab shows a date in the user's own format
- Return and Escape keep UTERM-022's rules while a picker is open
- `QuestionsUITests` answers each type and reads back its answer

**As built:**

Three probes ran in the VM before the widget work, and a fourth and fifth in the running app.

- `NSDatePicker` gets Return and Escape in its own `keyDown`, and passes both on to the form. No override is needed.
- A typed digit that could take a second one is not committed when Return arrives. The picker commits it while it
  handles that Return, before it passes the key on. A button press leaves it uncommitted, and only giving up the
  keyboard commits it, so a press asks the picker to give the keyboard up and take it back.
- No system calendar is proleptic. `gregorian` and `iso8601` both show Julian dates before 1582-10-15, in the picker and
  in `DateFormatter`. `DateFormatter.gregorianStartDate` changes a formatter's text and not what the picker draws. The
  picker also names no era, so year 0000 draws as year 1.
- In the app, Tab and Shift-Tab go round the picker's parts and never leave it. The picker now hands both to the
  form's Tab order, and the arrow keys move between its parts.
- The calendar overlay is left off. Escape closed it without reaching the form. Return did not submit the form, but it
  did not close the overlay either, and the next click on OK did not submit.

For a user of a calendar with the Gregorian months, a date before 1582-10-15 has the month and day the picker shows, per
"How precise a date-time answer is". A user of a calendar with months of its own gets the Gregorian date of the day they
see. A test walks every calendar identifier Foundation offers. On macOS 27 the Ethiopic Amete Alem calendar reads as
Gregorian, and is held to the same month and day.

A `date` picker runs in UTC. A `date-time` picker runs in the form's zone.

A year-0000 default takes the picker's lower bound off, and the picker's delegate holds it, for the Gregorian and ISO
8601 calendars. A typed year is then one of the common era. The picker draws nothing for the era element. Year 1 cannot
be typed there, since 1 BC is year 0000 itself; stepping the year up reaches it. A step down from year 0000 does
nothing, and an edit of the month or the day stays in year 0000.

Left undone:

- The second of two equal local times at a daylight-saving change cannot be picked. An untouched default keeps it.
- A default on 1582-10-05 to 1582-10-14 shows ten days later, since the system's calendar has no such label. It still
  answers as written.
- A default in year 0000 shows as year 1 in the picker, with no era. The resolved tab names it.
- What VoiceOver says for the picker was not heard. The accessibility labels of "No date", Choose, and Clear are
  pinned by tests.

### M4: The user's checks

**Status:** DONE

Amended 2026-12-22; see Decision Log.

- The user reviews screenshots of choice details, `multi` with `other`, and the four new types, in light and dark,
  and confirms the layout
- The user hears VoiceOver read a choice's detail with its choice, for a radio, a checkbox, and a pop-up item
- The user hears VoiceOver read the notice when a `url` field refuses an edit past 32 KiB
- The user hears what VoiceOver says for a date picker, its "No date" state, Choose, and Clear

**As built:**

- The milestone itself changes no product code. Its screenshots showed each date picker cutting off the right edge of
  its last glyph on macOS 26, a defect of the date widgets that is fixed on its own, with a package test.
- Two UI tests keep sixteen screenshots, eight states in light and dark, under the review id
  `form-choices-and-new-types`: choice details, the open pop-up, `multi` with `other` short and long, the two address
  refusals, the `url` notice, the date controls, and a resolved tab. The test checks that each state is present and
  judges nothing about the look.
- Each is a capture of the window, except the open pop-up's, which is of its menu.
- The `url` notice is reached with the text system's kill and yank, so the test writes to no pasteboard.
- Still waiting for the user: the review of those screenshots, and the three VoiceOver checks. No one has confirmed the
  layout.
- The hand-check bundle was not regenerated.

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

- 2026-12-21: Review start: 4 milestones, 8 settled decisions, 6 risks, no `**Live after:**` lines or row gates; one
  out-of-scope statement, that the Claude Code hooks are not part of this proposal. The user asked for a design review of
  the open questions, in autonomous mode. Proposal as of the commit
  "Draft a proposal for form choice details, values, and date and link types".

- 2026-12-21 (autonomous): The free text travels apart as `{"other": "text"}` for `choice` and `multi`, with defaults in
  the same shape, a refusal of a free text equal to a label, and shorthands that unwrap it. A plain answer would refuse
  text equal to a hidden value.
- 2026-12-21 (autonomous): A pop-up choice shows its detail as a native subtitle, and the selected detail shows under
  the closed pop-up. M1 probes the subtitle and VoiceOver first. A failed probe falls back to radios in a scroll box.
- 2026-12-21 (autonomous): A choice's label and value are capped at 256 bytes, and its detail at 500. Correction of
  fact in the caps question: it said "Under every option below, a question of 64 choices at full size passes the 32 KiB
  cap: 64 × (256 + 256 + 256) is 49,152 bytes." The budget-derived option fits by its own terms, so the sentence now
  says "every option but the last".
- 2026-12-21 (autonomous): `email` accepts RFC 5321's `Mailbox`, and `url` accepts RFC 3986's `URI`, fragment
  included, matching JSON Schema's `email` and `uri` formats.

- 2026-12-21 (autonomous): A date-time picker shows minutes. An edit answers to the minute, and an untouched default
  answers its own instant exactly, in the local offset. Refusing or rounding a default with seconds would refuse or
  change ordinary RFC 3339 defaults.

- 2026-12-21 (autonomous): `date` and `date-time` take no `minimum` or `maximum`. No named caller sends a date
  bound, and adding the keys later breaks no spec.

- 2026-12-21 (autonomous): `email` and `url` take `minLength` and `maxLength`, not `pattern`. `email` caps at 1024
  bytes with RFC 5321's length limits in its check, and `url` caps at 4096 with its widget holding longer input. Answers
  that fail past a button that does not validate are sent as `null`. A cap that cuts could turn a paste into another
  valid value.

- 2026-12-21 (autonomous): No shorthands for the four new types. `uniterm ask form` and `uniterm/ask` ask them, as they
  ask `boolean` and multiline `text` today.

- 2026-12-21 (autonomous): The coherence review found no inconsistency, gap, or weak decision at the design level.
  Its five implementation findings became checks: a `multi` with `other` takes one entry past its choices, free-text
  defaults reach the widget, M1 lists the cap and empty-text refusals, the scroll-box fallback applies only to detailed
  choices, and a `date-time` default's length is capped. The proposal loop converged on its first pass.
- 2026-12-21 (autonomous): Risk review. Added the risk that a native subtitle fails in a pop-up or under VoiceOver,
  rated medium likelihood since nothing has checked it, and mitigated by M1's probe and the scroll-box fallback. The
  other risks are compliant, and none is high likelihood and high impact.

- 2026-12-21: Review gate: kept all. No decision was contested, and no override is pending.
- 2026-12-21: Accepted by the user after the review. No decision earns an ADR: the version-0 rule for the form spec is
  already the project's rule for every external version.
- 2026-12-21: Scheduled as UTERM-084 M1-M4 in queue.md.
- 2026-12-22 (autonomous, work-queue best guess): "How an answer marks the free text" said the shorthands "print the
  plain text they print today, with and without `--json`". It now also says that a typed answer equal to a choice is
  refused. Before, `ask choose --other` took such text and printed it, since a choice was both its value and its label.
  The decision's own rule refuses a free text equal to a label, and a shorthand's choice is its own label. The same
  pick still prints the same answer, so "Version skew" holds.
- 2026-12-22 (autonomous, work-queue best guess): A radio or checkbox with a detail takes "label, detail" as its
  accessibility title, the form a pop-up item with a subtitle exposes. The form sets each control's accessibility help to
  the question's text and to its error, so a detail cannot ride there. "Where a choice's detail shows" said only that
  radios and checkboxes show each detail under its choice.
- 2026-12-22 (autonomous, work-queue best guess): The Other checkbox of a `multi` sits below the scroll box, so it stays
  in view however long the list is. Added to "Where a choice's detail shows".
- 2026-12-22 (autonomous, work-queue best guess): A checked Other with no text sends nothing and counts toward no cap.
  Counting it would block a real choice for an entry the program never gets. While the checked choices fill
  `maxItems`, the Other field takes no input, so typing cannot pass the cap. Added to "How an answer marks the free text".
- 2026-12-22 (autonomous, work-queue best guess): The `multi` widget puts the free text after the values, also when the
  default lists it first. The widget lays the choices out in the spec's order with Other last, and answers in that order.
  Added to "How an answer marks the free text".
- 2026-12-22 (autonomous, work-queue best guess): "What the `email` and `url` checks accept" now says that an address
  literal tagged `IPv6` must hold an IPv6 address. It said only that `email` accepts `Mailbox`, whose general address
  literal would take `[IPv6:zzz]`. Other tags still follow that rule. It also now says that a quoted local part's quotes
  count toward its 64 octets, and that neither check trims a surrounding space.
- 2026-12-22 (autonomous, work-queue best guess): "Which validation keys `email` and `url` take" said `email` caps its
  answer at 1024 bytes "as `string` does". A `string`'s `maxLength` lowers its cap, and an `email`'s does not, nor a
  `url`'s. A field cut at a lowered cap could turn a paste into another valid address, which the decision forbids.
- 2026-12-22 (autonomous, work-queue best guess): The `url` field holds up to the 32 KiB spec cap, and refuses an edit
  past it whole, with a notice. The decision and M2's check said only that it holds input past 4096 bytes. A field with
  no bound at all would take any paste, and one that cut at its bound could make another URL.
- 2026-12-22 (autonomous, work-queue best guess): A refused edit is announced to VoiceOver at high priority, and its notice clears on the next
  edit the field takes. The decision said only that a notice says so. The refusal changes nothing on screen but the
  notice, so a VoiceOver user would otherwise not learn of it. The notice takes no room before the first refusal and
  keeps its place after it, by the rule the line under a pop-up follows.
- 2026-12-22 (autonomous, work-queue best guess): An `email` or `url` answer that fails only `minLength` or `maxLength`, past a button that does
  not validate, is sent as typed. The decision named only a failed grammar or cap as `null`. A length key is the
  script's own rule, and the text is still a whole address.
- 2026-12-22 (autonomous, work-queue best guess): An `email` or `url` `default` that fails its grammar or cap is refused when the spec is read,
  and an empty one is allowed. The decision did not speak of defaults. Every other typed default is checked so, and a
  `string` takes an empty one.
- 2026-12-22 (autonomous, work-queue best guess): `url`'s `minLength` and `maxLength` read up to 4096, its cap. The decision gave a limit only
  for `email`'s keys.
- 2026-12-22 (autonomous, work-queue best guess): An edit that shortens a `url` field already past 32 KiB is taken. The decision refused "an
  edit that would take the field past" the limit. Refusing a shortening one would leave such a field stuck.
- 2026-12-22 (autonomous, work-queue best guess): A leading or trailing space gets its own message, ahead of the grammar's. The decision did not
  speak of messages. A stray space from a paste is hard to see, and the grammar's message would not name it.
- 2026-12-22 (autonomous, work-queue best guess): The `email` and `url` fields turn off the system's text substitutions, through a field editor of
  their own. The decision did not speak of them. A replacement with no space in it turns one address into another
  with nothing to refuse it. `string` and `text` fields are unchanged.
- 2026-12-22 (autonomous, work-queue best guess): An input method's composition that ends past 32 KiB is taken back whole. A field's formatter
  is not asked about marked text, and refusing only the commit would leave the marked text in the field.
- 2026-12-22 (autonomous, work-queue best guess): "How precise a date-time answer is" said an untouched default is
  "moved to the user's local offset". It now also says that the zone is fixed when the form opens, that an offset with
  seconds is rounded to the minute, since RFC 3339 cannot write one, and that UTC is written `+00:00`, so every answer
  has one shape.
- 2026-12-22 (autonomous, work-queue best guess): A `date-time` default whose instant is outside
  0000-01-02T00:00:00Z to 9999-12-30T23:59:59Z is refused. Refusing by local year would make a spec read for one user
  and not another. The range gives up two days at the ends. The decision named no range. A space in place of the `T`
  and an empty default are refused too, the default is capped at 64 bytes, and neither date type takes `placeholder`.
- 2026-12-22 (autonomous, work-queue best guess): Every system calendar with the Gregorian months is Julian before
  1582-10-15, and no calendar identifier or formatter setting makes the picker proleptic. So the picker converts through
  the calendar it draws with: the answer before then has the month and day shown. The other choice, the proleptic date of
  the day shown, would answer another day than the user saw. A 29 February that only the Julian calendar has moves to
  1 March in the picker. The applet asks the calendar how it reads two days of 1500, so no list of identifiers can fall
  behind. Added to "How precise a date-time answer is".
- 2026-12-22 (autonomous, work-queue best guess): Tab and Shift-Tab leave the date picker for the form's next and
  previous stop, and the arrow keys move between its parts. The system's picker keeps Tab for itself and goes round its
  parts forever, which would end the form's Tab order at the first date question. The picker names no selected part, so
  Tab cannot walk the parts and then leave.
- 2026-12-22 (autonomous, work-queue best guess): The date picker's calendar overlay is left off. A probe in the app
  showed Return leaving the overlay open, with the next click on OK not submitting.
- 2026-12-22 (autonomous, work-queue best guess): Choose answers at once, today for a `date` and the current minute for
  a `date-time`, since the picker has no empty state.
- 2026-12-22 (autonomous, work-queue best guess): A `date` picker runs in UTC, and the form's zone only finds today for
  Choose. In the form's zone, a day the zone skipped, as Samoa skipped 2011-12-30, showed as the next day while the
  untouched answer named the day itself. Added to "How precise a date-time answer is".
- 2026-12-22 (autonomous, work-queue best guess): A resolved tab shows a medium date and a short time, or a medium time
  when seconds or a fraction are not zero, at the answer's own offset with no offset printed. The decision did not say
  how the tab shows one. Added to "How precise a date-time answer is".
- 2026-12-22 (autonomous, work-queue best guess): The calendar and locale are fixed when the form opens, as the time
  zone is, so a change of settings does not move an open form's picker under its answer. Added to "How precise a
  date-time answer is".
- 2026-12-22 (autonomous, work-queue best guess): A local time the clock skips at a daylight-saving change becomes one of
  the times beside it, as the system's picker gives it: the later one when typed or stepped up onto, the earlier one when
  stepped down onto. uniterm adds no rule of its own. Added to "How precise a date-time answer is".
- 2026-12-22 (autonomous, work-queue best guess): The two places where the picker differs from the answer, a default on
  1582-10-05 to 1582-10-14 and a default in year 0000, are now exceptions in "How precise a date-time answer is", which
  otherwise contradicted them.
- 2026-12-22 (autonomous, work-queue best guess): A year typed into a year-0000 default is taken as one of the common
  era. The picker counts year 0000 as 1 BC without naming the era, so a typed year was one before it, the lower bound
  refused it, and the field looked stuck. Showing the era was tried: the picker draws nothing for it.
- 2026-12-22 (autonomous, work-queue best guess): M4 said only "The user reviews screenshots of choice details, `multi`
  with `other`, and the four new types, in light and dark, and confirms the layout". It now also lists the three
  VoiceOver checks that M1, M2, and M3 left to the user, so one milestone names every check that waits for the user. The
  first check is unchanged.
- 2026-12-22 (autonomous, work-queue best guess): "How an answer marks the free text" said only that the checker refuses
  a free text equal to a choice's label. It now also says that a button that does not validate sends such a text as typed,
  as an `{"other": …}` record. UTERM-022's "Buttons" has that button submit unchecked, and the record still tells the
  program that the user typed it and picked no choice.

## References

- UTERM-022 "Risks", "`uniterm ask`'s output and exit codes become a published contract": its output clause, which this
  proposal also supersedes in part
- https://code.claude.com/docs/en/hooks, "AskUserQuestion" and "Elicitation"
- https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation, "Requested Schema"
- ADR-13: C1 relaxes a version-0 wire's protocol, and P4 leaves a carried contract to its own rule
- UTERM-022 "Risks", "The form spec becomes a published contract": the additive rule this proposal supersedes in part
