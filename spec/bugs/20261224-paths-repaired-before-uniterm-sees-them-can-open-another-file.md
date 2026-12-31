# Paths repaired before uniterm sees them can open another file

**Status:** open
**Observed:** 2026-12-24
**Purpose:** uniterm acts on the exact name it was given, and refuses when part of it was lost or replaced, per
[ADR-19](../adr/ADR-19-exact-file-names.md) P1, lines 22 to 24.
**Reach:** unproven; on a volume that allows names that are not valid UTF-8, pick such a file in the open panel and drop
it from Finder, and check which path an applet gets. The text case as described below was not reached on 2026-12-28.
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

## Triage on 2026-12-28: may be by design

### Contract

[ADR-19](../adr/ADR-19-exact-file-names.md) is accepted. Its carve-out C1, at lines 30 to 32, covers a name that "was
changed before it reached uniterm, and uniterm has no way to get the original". Line 39 accepts that an action can then
reach the wrong file. Lines 51 and 52 name this bug as the one behind C1.

### What was run

Temporary package tests ran in the VM and were removed afterwards. The first drove a real terminal surface.

- The text case does not happen as described. A link found in printed text stops before U+FFFD. Printed
  `/tmp/dir/a<byte FF>` hovered and opened as `/tmp/dir/a`. Printed `/tmp/dir/b<U+FFFD>.txt` opened as `/tmp/dir/b`. So
  a click on either does not open the file named with U+FFFD. Ghostty's path pattern, `path_chars` in
  `src/config/url.zig`, does not take that character.
- An OSC 8 link that holds the byte FF showed U+FFFD on hover. The click handed over no text, so
  `TerminalApplet` refuses it as not valid UTF-8.
- `URL(fileURLWithFileSystemRepresentation:)` turns the byte FF into U+FFFD.
- A pasteboard that holds `file:///tmp/a%FF` is not repaired. The URL read from it has an empty path, so it names no
  other file.

### Not run

No open panel pick, Finder drop, or volume that allows such names. What the panel or Finder hands over is not known.
If either repairs the name first, C1 covers it. If neither does, the pasteboard probe suggests an empty path, which
was not followed through an applet.

### Is it a bug?

No contract is broken in what was seen. The text case is not reachable through a link that the terminal finds itself.
The URL case is the one C1 names.

### Seen along the way

A link found in printed text also stops at other characters. Printed `/tmp/report<emoji>.txt` hovered and opened as
`/tmp/report`. The hover shows the shortened path before the click. This is not the fault this bug describes.

## Sweep triage on 2026-12-30: by-design candidate

The contract is ADR-19 C1, at lines 30 to 32 of [ADR-19](../adr/ADR-19-exact-file-names.md), with the consequence at
line 39. The repro and what was run are under the 2026-12-28 triage above. Nothing was run again.

A trace of the code agrees with that run. `TerminalLinkTarget.fileLink` refuses a `file:` link whose escapes decode to
bytes that are not text. The file drop handlers in the text, image, and data viewers take the URLs that AppKit builds.

C1 applies only while uniterm has no way to get the original. Whether the drop pasteboard still holds the original bytes
is not checked. The Reach check above would settle it.

The shortened link seen on 2026-12-28, where `a` followed by the byte FF opens as `a`, is not covered by this triage.
It has the cause that
[a link in printed text stops at some characters](20261228-a-link-in-printed-text-stops-at-some-characters-and-names-another-path.md)
describes.
