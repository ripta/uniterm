# ADR-17: Interface Consistency

**Status:** accepted
**Date:** 2026-11-26

## Context

uniterm shows the same kinds of thing in many places, in the app itself and in each built-in applet. Each place is
built by its own code, so each can drift to its own look, its own wording, and its own behavior. uniterm offers
interfaces to programs as well as to people, and those can drift the same way.

When they drift, the user has to learn the same thing again in each place. A tab that closes one way in one applet
and another way in the next cannot be predicted in a third.

Wording is one case. uniterm names the same action or object in several places.

When the wording drifts, the user has to learn two names for one thing. A search in the palette for the word the menu
uses finds nothing. An App Shortcuts remap matches a menu item by its title, so it cannot follow a command whose title
changes from place to place. The user also cannot tell whether two differently worded items do the same thing.

The rule governs what is built into uniterm or bundled with it. A script, a controller, or a driver that is neither is
written by its author. Its titles, its look, and its behavior are the author's, and uniterm does not hold them to this
rule.

A rule about where an action may appear is a separate question. Some actions belong in one place only. This ADR does
not decide that.

## Principles

- **P1**: The same kind of thing looks, reads, and behaves the same wherever uniterm or a built-in applet shows it. A
  tab is the same tab in every applet that has one. The same holds for a button, a palette item, a menu item, an
  action, and a marker. The user then learns each thing once, and can predict it in an applet they have never used.
  What a thing reads as is part of this. One thing has one name to learn, to search for, and to remap, wherever it
  shows.
- **P2**: A built-in applet that needs something the app already has gets the standard one. It adds to the standard
  where its content needs more, and never replaces it with its own version. A second version would behave a little
  differently, and the user could not tell which they were looking at.
- **P3**: The rule holds for every interface uniterm offers, not only the one on screen. An interface that a script
  or a program uses names the same thing by the same word and handles it the same way throughout. One thing also
  keeps one name across interfaces, so a word the user sees on screen means the same thing in a script. An author
  then learns each thing once, as a user does.

## Carve-outs

- **C1** (relaxes P1 and P2): A place whose context does not make the target or scope obvious may add the words that
  supply it. One example is an action on "this pane" shown where it is not clear which pane that is. The added words
  name what the context would otherwise have said. Leaving them out would make the item ambiguous, and being clear
  outranks being identical.
- **C2** (relaxes P1): A surface whose purpose is to show uniterm's internal state as it is may show internal words and
  raw values in place of the names the rest of the app uses. A diagnostic inspector is one example. Its reader wants
  what the code holds, and a translated name would hide that. The surface makes plain that it shows internals, so its
  words are not taken for a second name.

## Consequences

- An action shown in several places takes its words from one source, or every place must be checked against the others.
  The same holds for how a tab, a button, or a marker looks and behaves.
- Renaming an action renames it everywhere at once. An App Shortcuts remap of the old title stops matching in every
  place, not in one.
- A change to a standard thing reaches every applet at once. No applet keeps the old behavior for itself.
- A new built-in applet starts from the standard tab, button, and action. A need the standard does not meet is met by
  adding to the standard, which costs more than a version of the applet's own.
- A rename on screen is a rename in every interface. For an interface that programs rely on, that is a breaking
  change, and ADR-13 governs when it may land.
- Nothing here requires an action to appear in more than one place.

## Alternatives Considered

- **Let each place word an action for its own setting.** Each item reads well alone, but the user must learn every
  variant, and a search or a remap finds only one of them.
- **Let each applet build the tabs and buttons that suit its content.** Each applet fits its content well alone. The
  user then learns each applet apart, and what they know of one says nothing about the next.
- **Hold only wording to the rule.** Two tabs that read the same and behave differently mislead more than two names
  for one thing do.
- **Show every action in every place, so the wording follows from one list.** That would put actions where they do not
  belong. Where an action appears is a separate decision from how it reads.

## Amendments

- 2026-11-30: Narrowed P1 and P2 to uniterm's own wording, and said so in Context. A program's titles are its author's
  text, which uniterm does not hold to its standards. The rule's reasons, one name to learn, search, and remap, are
  about uniterm's own items. Removed from P1: "Wherever uniterm shows the same action or the same object, it uses the
  same words." Removed from P2: "Two items that do the same thing read the same, even when different code provides
  them."
- 2026-12-24: Widened P1 and P2 from wording to how a thing looks, reads, and behaves, and from menus and markers to
  every built-in applet. Same wording was one case of the rule's reason: a user who learns a thing once can rely on it
  everywhere. That reason holds for a tab or a button as it does for a title. The title was "One Thing Reads the Same
  Everywhere". Removed from P1: "Wherever uniterm shows the same action or the same object in its own words, it uses
  the same words. That covers the main menu, the palette, right-click menus, pop-up menus, and markers. One thing then
  has one name to learn, to search for, and to remap. Two wordings would leave the user unsure whether they mean one
  thing or two." Removed from P2: "Two of uniterm's own items that do the same thing read the same, even when different
  code provides them. What the user sees is the action, not the code behind it. Different words would suggest a
  difference that does not exist."
- 2026-12-24: The scope now covers what is bundled with uniterm, and leaves alone only what is neither built in nor
  bundled. A bundled script or controller reaches the user as part of uniterm, so the user expects it to match.
  Removed from Context: "The rule governs uniterm's own wording. A controller, a script, or a driver is written by its
  author, and its titles are the author's text. uniterm does not hold that text to its own standards. An author may
  show one action under different words in different places."
- 2026-12-24: Added C2, which relaxes P1 for a surface that shows internal state as it is. P1's reason is a user who
  learns one name for a thing. A reader of raw state is after the internal word itself, and takes it for nothing else.
- 2026-12-24: Added P3, which holds every interface uniterm offers to the rule, the ones a script or a program uses
  included. The reason is the same as for the screen: whoever learns a thing once can rely on it everywhere.
- 2026-12-24: Took the names of applets and places out of P1 and Context, since the rule holds for whatever exists.
  Removed from P1: "A tab is the same tab in the terminal, the browser, and the viewers." and "in the main menu, the
  palette, right-click menus, pop-up menus, and markers." Removed from Context: "The main menu, the command palette,
  right-click menus, pop-up menus, and markers such as badges and outlines can each show it." and "Some actions belong
  in the menu only, some in the palette only, and some in a right-click menu only."
- 2026-12-24: Removed a consequence that tracked work to do: "Existing titles that differ between places need a
  review. Each one either changes to match, or names the context C1 lets it add. Existing places that differ in look
  or behavior need the same review." Added the consequence that a rename reaches every interface.
- 2026-12-24: Retitled to "Interface Consistency". The rule covers look and behavior as well as wording, and a plain
  name says that.

## References

- `spec/bugs/20261126-file-menu-shows-two-open-items-for-viewers.md`, whose fix raised this rule
- [ADR-15](ADR-15-a-programs-operation-is-the-users.md): an action means one thing whoever starts it, as it does here
  wherever it shows
- [ADR-13](ADR-13-outside-wires-stay-compatible-across-versions.md): when a rename may land in an interface that
  programs rely on
- `docs/interface-guidelines.md`, which says what the standard things are
