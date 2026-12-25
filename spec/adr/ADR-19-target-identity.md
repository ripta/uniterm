# ADR-19: Target Identity

**Status:** proposed
**Date:** 2026-12-24

## Context

The user, a program, and uniterm itself all point at things to act on: a file, a row in a list, a pin on a map, a link
on screen. The thing can change between the moment it is pointed at and the moment uniterm acts. Its name can also stand
for more than one thing. An action can then land on something that nobody chose.

The plain tools allow both. Two names that differ only in form can compare as equal. Decoding a name can turn two
names into one text. A list can keep a position when other content moves into it. A path that was checked can lead to
another file when it is opened.

This cuts across every part of uniterm that acts on a file, a row, or other content. ADR-02 and ADR-16 give
panes and tabs an identity. ADR-14 decides whether a program may act. None of them covers which file, row, or content an
action lands on, or what the user and uniterm act on.

## Principles

- **P1**: A thing is identified by its exact identity, never by how it looks or where it sits. For a name or path, that
  is its exact bytes. uniterm refuses a name it cannot carry exactly, or keeps its bytes. Two spellings count as one name
  only where the volume that holds the file treats them as one. Two things can look alike, and a position can pass to
  something else.
- **P2**: What was checked or shown is what is acted on. The identity is confirmed as late as the system allows. When
  uniterm cannot be sure that it is the same thing, it refuses. A check or a look says nothing about whatever took its
  place. A path that nothing has checked means whatever file is there when it is opened. A command on the focused pane,
  or on all other tabs, means what is there when it is chosen.
- **P3**: Text made for display may be repaired or shortened, and it never leads back to a file by itself. What is there
  can then be shown without giving anything a way to act on the repair.
- **P4**: A refusal is never silent to the one who asked. An action that did nothing looks done, and a file left out with
  no word looks absent.

## Carve-outs

- **C1** (relaxes P1 and P3): text that reached the screen already repaired. The screen no longer holds the original
  bytes, so uniterm cannot tell the repair from a real name.
- **C2** (relaxes P1): a path that the system repaired before uniterm saw it. uniterm receives only the repaired text.

## Consequences

- P2 does not promise safety from another program that swaps a file during the last system call. Some calls, such as
  starting a program or replacing a file, take only a path. No check can sit inside them.
- A selection, a menu, or a question holds the identity of its thing, not its position. When the thing is gone, nothing
  is selected, and the action is refused.
- An answer covers only what the question showed. When that changes while the question is open, uniterm asks again.
- A file whose name is not valid UTF-8 can be seen. Outside C1 and C2, it cannot be used through uniterm until it is
  renamed.
- Where C1 or C2 applies, an action can land on another file, and uniterm cannot detect it.
- A value uniterm inherits from its environment and cannot decode is dropped. Only the log says so, since nobody asked
  for that value.

## Alternatives Considered

- **Cover only repaired names.** It is a smaller rule. The same wrong action also comes from a reused position, a changed
  file, and names that compare as equal.
- **Act on the nearest match.** An action seldom fails, and a selection never goes empty. The user finds out only
  afterward that it landed elsewhere, or never does.
- **Carry raw bytes everywhere.** Files with unreadable names would stay usable. Every applet contract, stored record,
  and wire that carries a path as text would have to carry bytes instead.

## Amendments

- 2026-12-24: Retitled from "uniterm Acts on Exactly What Was Meant, or on Nothing". Context no longer names one
  language's behavior or the parts of uniterm the rule touches, and C1 and C2 state their conditions without tracking a
  bug. No principle changed. Removed from Context: "The plain tools allow both. Swift calls two names equal when their
  bytes differ only in Unicode form. Decoding bytes that are not valid UTF-8 can turn two names into one text. A table
  keeps its selected row number when other content moves into that row. A path that was checked can lead to another file
  when it is opened." and "This cuts across terminal links, file opening, the File Explorer, the viewers, saves, and
  consent." Removed from C1: "text already drawn on screen with U+FFFD in place of bytes that are not text. The screen
  no longer holds the bytes, so uniterm cannot tell the repair from a real name. It holds until the bug in References is
  fixed." Removed from C2: "a path that the system repaired before uniterm saw it. uniterm receives only the repaired
  text. It holds until the bug in References is fixed." Removed from Alternatives: "names that Swift calls equal".

## References

- [Paths repaired before uniterm sees them](../bugs/20261224-paths-repaired-before-uniterm-sees-them-can-open-another-file.md):
  the bug behind C1 and C2
- [UTERM-087](../proposals/UTERM-087-file-explorer-applet.md): where the rule was first raised, for repaired names
- [ADR-02](ADR-02-pane-tree-nodes-have-stable-ids.md): stable, retired identity for pane-tree nodes
- [ADR-14](ADR-14-controller-authority.md): P7 and P11, whether a program may act, judged at the effect
- [ADR-16](ADR-16-place-identity.md): P1 and P3, how a program and the user designate a place
- [ADR-18](ADR-18-saved-data-across-builds.md): stored data a build cannot read is never acted
  on
