# UTERM-073: Open With Shows the Choices It Cannot Read

**Status:** accepted
**Created:** 2026-11-27
**Updated:** 2026-12-09

## Dependencies

- ADR-18, whose principle P5 this proposal applies to the saved Open With choices. ADR-18 is still proposed
- UTERM-015, which built the Open With chooser and its saved choices
- UTERM-067, whose M1 found the gap below

## Impacts

None.

## ADR Deviations

- ADR-18 Consequences, no carve-out: the ADR says a user who wants an unread entry gone removes it in a build that
  understands it. Here a build clears, or replaces, a choice it cannot read. The entry's key is the file type, which
  this build reads, and the user is told what the clear removes. No principle is departed from.

## Summary

The user can see that the saved Open With choices hold an entry this build cannot read, and can clear it. Today the
chooser drops such an entry from view. It shows no sign of it and offers no clear for it.

## Motivation

UTERM-067 M1 checked the `openWithChoices` defaults key against ADR-18. Each entry reads on its own, and a save writes
every other entry back as stored. M1 recorded that P1 to P4 meet.

That holds while the key holds a dictionary. This review found one case where P2 falls short. When the whole value
under the key is not a dictionary, a save replaces it with a one-entry dictionary. The store's own test says such a
value stays, but the test only reads.

P5 falls short. `SavedChoiceStore.choices()` keeps only entries whose value is a non-empty string. An entry with any
other value never reaches `hasStoredChoice`, so the chooser offers no clear for it. A build that cannot read an entry
a newer build wrote, such as one that holds a record in place of an applet type ID, shows no sign of it.

The entry is not out of reach, though. Saving a new choice for the same type replaces whatever is stored for it. So a
user who ticks "Always use this" already removes an entry they were never shown.

The gap costs no authority, since a choice only picks which applet opens a file. ADR-18 relaxes only P1 through C1, so
the gap is still a gap.

## Design Decisions (Settled)

### What this proposal builds

Decision: the user chose four directions at the review gate. The decisions below hold the mechanism under each.

- The chooser says when a stored choice is not used, and offers to clear it, over saying so with no clear
- The line shows for a value this build cannot read, and also for a choice it reads and will not use
- The save that replaces a whole value this build cannot read is fixed here, not left to a bug
- Nothing more is built for a choice saved for a type no applet in this build declares

**Decided by:** user, 2026-12-08

### What the user sees for an entry this build cannot read

Original question: what does the user see for an entry this build cannot read? The candidates were to treat a stored
value of any kind as a stored choice, to show a count in the Settings window, or to show nothing and drop P5.

Decision: a value of any kind stored for the file's exact type counts as a stored choice. The chooser offers Clear
Saved Choice for it, as it does today for a choice it can read. When this build will not use the stored choice, the
chooser also says so in one line. Routing never acts on a value this build cannot read.

The line appears in three cases: the value is one this build cannot read, it names an applet this build lacks, or it
names an applet that no longer declares the type. The line tells the user three things:

- A choice is saved for this type, and this build does not use it
- The choice is kept as it is until the user changes it
- Clearing it, or saving a new choice for the type, removes it for every version of uniterm

The line never says a newer version wrote the choice. A build cannot tell a newer build's value from a damaged one,
as UTERM-067 settled for the trust store.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: ADR-18 P5 asks that the user can see the entry exists. A bare Clear button shows a choice is stored, but
not that this build ignores it. Clearing then changes nothing here, since the file already opens by rank, and its only
effect is deleting a choice another build reads. The line makes both removals informed: the clear, and the overwrite
that saving a new choice already does.

Dissent left standing: UTERM-067 decided that no action removes kept entries from the trust store, and ADR-18's
Consequences say a user removes an entry in a build that understands it. UTERM-067 turned down a Remove action because
its label can be wrong, so it can delete a newer build's valid approval. That reason applies to this Clear too. This
decision lets a build remove an entry it cannot read anyway, for three reasons. A choice grants no authority, so the
loss is a preference the user sets again. The line tells the user what the clear removes before they press it. Saving
a choice for the type also replaces the entry already, so withholding Clear alone would protect nothing, and
withholding both would stop the user from saving a choice in this build. The type is the entry's key, and this build
reads the key, so removing by key reads no part of the value and ADR-18 P4 holds.

Leaves undone: a choice saved for a type that no applet in this build declares is never shown. Open With refuses such
a file before any chooser appears, so there is no place for the line. Such a file may still open through its
extension. Routing reads a saved choice only when the file's own type matches an applet's declared type, so the choice
is never acted on.

Turned down:

- The Clear button with no line. Leaves undone: the user deletes another build's choice without being told this build
  never used it.
- The line with no Clear for a value this build cannot read. It matches UTERM-067. It leaves the overwrite through
  saving in place, or it needs a rule that refuses to save a choice for that type.
- A count in the Settings window. It adds an Open With section to Settings, names no type, and offers no clear.
- Showing nothing. It drops ADR-18 P5, which has no carve-out for a store that grants no authority.

### A save never replaces a whole value this build cannot read

Original question: what happens when the whole value under the `openWithChoices` key is not a dictionary? Today a read
shows nothing, and a save replaces the value.

Decision: the store leaves a value that is not a dictionary untouched. A save writes nothing and reports that it wrote
nothing. A clear already writes nothing. While the value is unreadable, the chooser turns off "Always use this" and
says in one line that this build cannot read what is stored for saved choices. The line says the stored value is kept
unchanged, and that this build cannot save a choice while it is there. It names no build that could read the value,
since the writers' rule below means no uniterm build stores one. Files still open by rank or by the user's pick each
time. No Clear button and no per-type line appear, since no per-type entry can be read.

The store also carries a rule for its writers: the key always holds a dictionary from a type to a value. A build that
needs another shape for the whole value takes a new defaults key. Builds from before this proposal replace a
non-dictionary value on a save, and only the writer's rule protects a newer build from them.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: ADR-18 P2 keeps data a build cannot read exactly as written, and the store's own test says this value
stays. Writing nothing is the one choice that is safe whether the value is newer or damaged, which a build cannot tell
apart.

This is an addition. The Summary covers showing an entry, and this brings in the P2 work for the whole value, a new
chooser state, and M2.

Leaves undone: with such a value stored, this build has no way to save a choice and no in-app way to remove the value.
The user removes the key outside uniterm. No uniterm build has written such a value.

Turned down:

- Leaving it out and filing a bug. The save keeps replacing the value silently, against the store's own test.
- Keeping the value aside under a second key and starting fresh. Its writer never finds its data again, and a second
  unreadable value replaces the first aside copy.
- Keeping the overwrite and saying so in the chooser. It withdraws the contract the store's test states.
- Refusing by default, with a Replace Saved Choices action. It adds a destructive action for a state no build produces.

## Design Decisions (Open)

None.

## Risks

- **A clear or a new saved choice removes a choice another build reads** — likelihood: low, impact: low.
  Mitigation: the chooser's line says the stored choice is not used here, and that clearing it or saving a new one
  removes it for every version. The loss is one preference for one type.
- **ADR-18 is still proposed, and P5 may narrow to stores that grant authority** — likelihood: low, impact: low.
  Accepted: the line and the refusal would then be more than the ADR asks, and neither harms anything. The user decides
  the ADR's text, so the design cannot mitigate it.
- **A whole value this build cannot read leaves the user unable to save a choice** — likelihood: low, impact: medium.
  Mitigation: the chooser's line says why, files still open by pick, and the writers' rule keeps uniterm builds from
  storing such a value. The user removes the key outside uniterm. Only the second decision carries this risk.
- **A build from before this proposal replaces a whole value of a new shape** — likelihood: low, impact: medium.
  Mitigation: the writers' rule gives a new shape a new defaults key, so no later build stores one under this key.
- **A choice for a type no applet in this build declares stays unseen** — likelihood: low, impact: low. Accepted:
  routing reads a saved choice only when the file's own type matches a declared type, so this build never acts on the
  choice, and no build today can produce one.

## Milestones

### M1: The chooser shows a choice it cannot read

**Status:** NOT STARTED

- A value of any kind stored for the file's exact type, an empty string included, makes the chooser offer Clear Saved
  Choice
- The chooser shows the line when a choice is stored and this build will not use it: a value it cannot read, an applet
  it lacks, or an applet that no longer declares the type. It shows no line for a choice it uses, or when none is stored
- The line says the choice is not used here, that it is kept, and that clearing it or saving a new one removes it for
  every version. It never says a newer version wrote it
- Routing never acts on an entry this build cannot read. The choices routing receives hold only the entries this build
  reads
- For a dynamic type, where no choice can be saved, opening a file leaves a stored value for that type untouched, and
  the line does not say that saving a new choice removes it
- Saving a choice for a type whose stored value this build cannot read writes the new choice, and leaves every other
  entry as stored
- Saving or clearing one choice leaves every other entry as stored
- A saved choice for a type that a file matches only through its extension never decides where the file opens
- Package tests prove the line's presence and absence through the chooser's alert: a value that is not a string, an
  empty string, a missing applet, an applet that no longer declares the type, a choice in use, and none stored

### M2: A save never replaces a whole value it cannot read

**Status:** NOT STARTED

- With a value under the key that is not a dictionary, confirming the chooser with "Always use this" on leaves the
  value exactly as stored
- A save that wrote nothing is not reported as saved, including when the value became unreadable after the chooser
  opened
- While the value is unreadable, the chooser turns off "Always use this", shows the whole-value line, and shows no
  Clear button and no per-type line
- The whole-value line says this build cannot read the stored value, that the value is kept, and that no choice can be
  saved while it is there. It names no other build
- The line's final wording settles whether it names removing the key outside uniterm as the way out
- The store's doc comment states the writers' rule: the key holds a dictionary, and a new shape takes a new key

## Decision Log

- 2026-11-27: Filed as a draft from UTERM-067 M1. The check of every store found a P5 gap in Open With. Nothing is
  decided.
- 2026-12-08: Review start: 1 milestone, 0 settled decisions, 1 risk, no `**Live after:**` lines or row gates, no
  out-of-scope statements; the user asked for an autonomous review of the open question. Proposal at commit "Check
  every store against ADR-18 and draft fixes for the ones that fall short".
- 2026-12-08: The chooser offers Clear for a stored value of any kind, and says in one line when this build will not
  use the stored choice. Converged in one critic pass. Dissent stands from UTERM-067's rule that no action removes
  kept entries. Corrected the Summary and Motivation, which said the chooser cannot clear such an entry: saving a new
  choice already replaces it. (autonomous)
- 2026-12-08: The line also shows for a choice this build reads and will not use: a missing applet, or one that no
  longer declares the type. ADR-18 P5 asks only about data a build cannot read. (autonomous, addition)
- 2026-12-08: A save leaves a whole value that is not a dictionary untouched, the chooser says so, and a new shape
  takes a new key. Converged in one critic pass. It adds M2 and the P2 work for the whole value. Corrected the
  Motivation's claim that P1 to P4 meet. (autonomous, addition)
- 2026-12-08: Coherence review. Recorded the ADR-18 Consequences deviation, corrected the reason given for UTERM-067's
  rule, and recorded as left undone a choice for a type no applet in this build declares. Six findings went to M1 and M2
  as checks. (autonomous)
- 2026-12-08: Risks rewritten. The clear risk is mitigated by the line. Added the proposed ADR, the whole-value dead
  end, older builds replacing a new shape, and the unseen choice for a type no applet in this build declares.
  (autonomous)
- 2026-12-08: Re-check. The whole-value line no longer points at a build that reads the value, since the writers' rule
  means none exists. Corrected the reason a choice for an undeclared type is never acted on. (autonomous)
- 2026-12-08: Growth: ADR-18 P5 has now forced a per-type line with three cases and a whole-value line, and a third case
  is open, a list for types no applet in this build declares. No further case is added. The question goes to the user.
- 2026-12-08: Review gate: kept all. The user chose the line with Clear over the line without it, chose to fix the
  whole-value save here, and chose to add nothing for a choice saved for a type no applet in this build declares. ADR-18
  P5 stays in force for Open With, with the two chooser lines as its cases.
- 2026-12-08: Review gate, second call: kept. The user chose to show the line for a choice this build reads and will not
  use, as well as for a value it cannot read. The four directions the user chose are recorded as their own decision.
  The mechanisms stay the review's.
- 2026-12-08: The user chose to correct UTERM-067's As built row for Open With, which said P1 to P4 meet.
- 2026-12-08: No decision earns an ADR. The writers' rule for the key applies ADR-18's Consequences, and the rest
  applies ADR-18 P2, P3, and P5.
- 2026-12-08: Accepted by the user.
- 2026-12-09: Scheduled as UTERM-073 M1-M2 in queue.md.

## References

- ADR-18: stored data a build cannot read is kept, and never acted on
- UTERM-015: cross-applet file opening
- UTERM-067: stores keep what they cannot read
