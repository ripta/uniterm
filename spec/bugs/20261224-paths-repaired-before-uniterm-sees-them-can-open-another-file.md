# Paths repaired before uniterm sees them can open another file

**Status:** open
**Observed:** 2026-12-24
**Validation:** not confirmed. A probe showed that `URL(fileURLWithFileSystemRepresentation:)` repairs bytes that are
not valid UTF-8. No click, panel pick, or drop was run.

## Observed

A name or path that is not valid UTF-8 can reach uniterm already repaired, with U+FFFD in place of each bad byte.
uniterm cannot tell the repaired text from a real name. When a file really has that name, uniterm opens it. There are
two cases.

- The terminal draws output bytes that are not text as U+FFFD. A Command-click on such a path on screen opens the file
  that really has the drawn name.
- AppKit and Foundation repair a path as they build a URL from it, as the open panel or a drop from Finder can.

## Cause

In the first case, libghostty hands over the screen's text, which no longer holds the bytes. In the second, the URL is
built inside the system before uniterm's code runs.

## Repro

Not run, since APFS refuses such names. It needs a volume that allows them, such as some network mounts, or a symbolic
link's target. Make a file whose name holds an invalid byte, and a second one with U+FFFD in that place. Print the first
name in a terminal and Command-click it. Pick the first file in the open panel. Expected: neither opens the second file.

## Fix

No choice is made. Each case needs a design call.

For text on screen:

1. Ask libghostty to mark the cells it replaced, or to give their bytes. uniterm would then refuse exactly the repaired
   links. It needs an upstream change, or a patch carried on the pinned version.
2. Refuse to open a path read from the screen that holds U+FFFD. It needs no library change, and it also refuses a file
   whose name really holds that character.
3. Ask before opening such a path, and say why. A real name stays usable, and the user has to judge which file is meant.
4. Keep the behavior.

For a URL from the system:

1. Read the bytes before a URL is built, such as from the pasteboard's own data on a drop, and decode them strictly.
   Whether the pasteboard still holds the original bytes is not checked. The open panel hands over only URLs.
2. Refuse a URL whose path holds U+FFFD. It also refuses a file whose name really holds that character.
3. Ask before opening such a path, and say why.
4. Keep the behavior.
