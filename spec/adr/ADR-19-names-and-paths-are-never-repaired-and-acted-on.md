# ADR-19: A Repaired Name or Path Is Never Judged or Acted On

**Status:** proposed
**Date:** 2026-12-24

## Context

A name or a path on macOS is a string of bytes, and uniterm carries names as text. Bytes that are not valid UTF-8 can be
decoded anyway, with a replacement character for each bad byte. Two different names can then become one text. A check or
an action on that text can land on another file than the one that was meant.

The local disk refuses such names, but a symbolic link's target can hold them there, and some other volumes allow them.
Names and paths reach uniterm from the system, from programs, and from files.

ADR-14 P7 requires a grant that covers a program's operation and its current targets. It covers only what programs do.
The same fault reaches what the user does and what uniterm does on its own.

## Principles

- **P1**: uniterm never repairs a name or path and then judges or acts on the repaired text. This holds for a name or
  path from the system, a program, or a file, whether the user, a program, or uniterm acts on it. For a name or path
  that is not valid UTF-8, uniterm refuses it or keeps its exact bytes. Two names can become one text, so the judgment
  or the action can land on another file.
- **P2**: Text made only for display may be repaired, and it never leads back to a file. A listing or a message can
  then show what is there without giving anything a way to act on the repair.
- **P3**: A refusal is never silent to the one who asked. A file that is left out with no word looks absent, and an
  action that did nothing looks done.

## Carve-outs

- **C1** (relaxes P1): text that a terminal has already drawn with U+FFFD in place of bytes that are not text. The
  screen no longer holds the bytes, so uniterm cannot tell the repair from a real name. It holds until the bug in
  References is fixed.
- **C2** (relaxes P1): a path that a system framework repaired before uniterm saw it. uniterm receives only the repaired
  text. It holds until the bug in References is fixed.

## Consequences

- A file with such a name can be seen. Outside C1 and C2, it cannot be used through uniterm until it is renamed.
- Every new place that takes a name or path from outside decodes it strictly, or keeps it as bytes.
- Where C1 or C2 applies, an action can land on another file, and uniterm cannot detect it.
- A value uniterm inherits from its environment and cannot decode is dropped. Only the log says so, since nobody asked
  for that value.

## Alternatives Considered

- **Repair the name and act on the repair.** It keeps one decoding everywhere, and the file looks usable. The repair can
  name another file.
- **Carry raw bytes everywhere.** Such files would stay usable, since two names never share their bytes. Every applet
  contract, stored record, and wire that carries a path as text would have to carry bytes instead.

## References

- [Paths repaired before uniterm sees them](../bugs/20261224-paths-repaired-before-uniterm-sees-them-can-open-another-file.md):
  the bug behind C1 and C2
- [UTERM-087](../proposals/UTERM-087-file-explorer-applet.md): where the candidate was raised
- [ADR-14](ADR-14-a-controller-controls-what-it-opened.md): P7, the targets a program's grant covers
- [ADR-18](ADR-18-unreadable-stored-data-is-kept-and-never-acted-on.md): stored data a build cannot read is likewise
  never acted on
