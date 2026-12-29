# A link in printed text stops at some characters and names another path

**Status:** open
**Validation:** one case seen on a real terminal surface in the UI test VM on 2026-12-28. Whether it is a bug is open

## Observed

The terminal finds paths in printed text with a pattern. The pattern stops at characters it does not know, so the link
can name another path than the one printed.

| Printed | Link | How checked |
|---|---|---|
| `/tmp/report` + an emoji + `.txt` | `/tmp/report` | Hovered and opened on a real surface |
| `/tmp/Copy (2).txt` | `/tmp/Copy` | The pattern alone |
| `/tmp/50°.csv` | `/tmp/50` | The pattern alone |
| `/tmp/a→b/c.txt` | `/tmp/a` | The pattern alone |

When a file with the shorter name exists, a Command-click opens it. When none exists, the click opens nothing useful.

## Is it a bug?

For: ADR-19 P1 says uniterm uses the exact name it was given, and "Copy (2)" is the name Finder gives a copy.

Against: plain text has no mark for where a path ends, so every terminal guesses. The hover shows the shortened path
before the click, and a click opens only what the preview showed. A program can print an exact link with OSC 8.

## Cause

`path_chars` and the branches that use it, in Ghostty's `src/config/url.zig` at the commit in `ghostty.pin`.
`TerminalApplet.openLink` then opens the text it is given.

## Options

1. Leave it. The hover is the guard.
2. Refuse a click when the text goes on past the link without a space, and say why.
3. Widen the pattern in a Ghostty patch, to take letters and symbols outside ASCII. Parentheses and spaces stay a guess.
