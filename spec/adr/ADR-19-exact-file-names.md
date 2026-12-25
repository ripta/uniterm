# ADR-19: Exact File Names

**Status:** proposed
**Date:** 2026-12-24

## Context

uniterm acts on files it did not name. A file's name is whatever its maker wrote, and it can hold characters that
software cannot show. To show such a name, or to hold it as text, software replaces the parts it cannot represent. The
result still looks like a name. It may name no file. It may name a different file.

Two files in one folder can then look like they have the same name. An action on the name as shown can reach the wrong
one, and nothing says so. The person who asked sees the action done, on a file they did not choose.

Many common tools do this without saying so. A rule is needed because the replacement is the default wherever a name
becomes text.

This ADR covers which name uniterm acts on. It does not say when two names count as the same.

## Principles

- **P1**: When uniterm acts on a file by name, it uses the exact name it was given. If any part of the name was lost or
  replaced on the way, uniterm refuses. The changed name may belong to another file, and nothing would show that the
  wrong one was used. Writing a name another way without losing anything, such as a full path, is not a change.
- **P2**: When a name is changed so that people can read it, the changed version is only for reading. uniterm never uses
  it to find a file. The file can then still be shown, and showing it cannot lead to the wrong one.

## Carve-outs

- **C1** (relaxes P1 and P2): the name was changed before it reached uniterm, and uniterm has no way to get the
  original. uniterm cannot be sure the name was changed, since a file can really have that name. A part of uniterm that
  loses the original itself is not covered.

## Consequences

- A file whose name uniterm cannot keep exactly may be shown, and uniterm refuses its own actions on it until the file
  is renamed. That is the cost of P1. Programs the user runs, such as a shell, can still use the file.
- Any part of uniterm that may change a name must make sure the changed version cannot be acted on later.
- A refusal is reported to whoever asked, as any failure is. An action that silently left a file out would look done.
- Where C1 applies, an action can reach the wrong file, and uniterm cannot be sure that it did not.

## Alternatives Considered

- **Act on the changed name.** It is what the tools do by default, and no action is ever refused. An action can then
  reach a file nobody chose.
- **Require every file to stay usable, whatever its name.** Nothing would be refused. Every part of uniterm, and every
  program that talks to it, would have to handle names that cannot be shown. P1 allows this where it is worth it, and
  does not require it.

## References

- [Paths repaired before uniterm sees them](../bugs/20261224-paths-repaired-before-uniterm-sees-them-can-open-another-file.md):
  the bug behind C1
- [UTERM-087](../proposals/UTERM-087-file-explorer-applet.md): where the rule was first raised
