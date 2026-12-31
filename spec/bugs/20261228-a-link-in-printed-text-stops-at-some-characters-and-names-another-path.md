# A link in printed text stops at some characters and names another path

**Status:** open
**Purpose:** a Command-click on a path in a terminal pane opens that file. The hover shows the target, and the click
opens exactly what was shown, per UTERM-015 "Who may open by terminal click", lines 433 to 443 (autonomous, lines 1099
to 1102), and [UTERM-018](../proposals/UTERM-018-open-in-nearest-capable-pane.md) line 647.
[ADR-19](../adr/ADR-19-exact-file-names.md) P1, lines 22 to 24, has uniterm act on the exact name it was given.
**Reach:** a user who Command-clicks a printed absolute path that holds an emoji, a symbol such as `°` or `→`, a comma,
an apostrophe, or parentheses after a space, such as in `ls "$PWD"/*` or a tool's output.
**Estimate:** medium, a Ghostty patch and an integration test. Open design calls: whether to leave, refuse, or widen;
which characters a wider pattern takes, U+FFFD among them; and for a refusal, when it applies and what it says. A
second reading on 2026-12-30 added two for a wider pattern: closing punctuation after a path, and joined emoji. See
"Critique 2026-12-30".

## Observed

The terminal finds paths in printed text with a pattern. The pattern stops at characters it does not know, so the link
can name another path than the one printed.

| Printed | Link | How checked |
|---|---|---|
| `/tmp/report` + an emoji + `.txt` | `/tmp/report` | Hovered and opened on a real surface |
| `/tmp/Copy (2).txt` | `/tmp/Copy` | The pattern alone |
| `/tmp/50°.csv` | `/tmp/50` | The pattern alone |
| `/tmp/a→b/c.txt` | `/tmp/a` | The pattern alone |
| `/tmp/dir/a` + the byte FF | `/tmp/dir/a` | Hovered and opened on a real surface |
| `/tmp/dir/b` + U+FFFD + `.txt` | `/tmp/dir/b` | Opened on a real surface |

The terminal draws a byte that is not text as U+FFFD, and the pattern stops there. So the last two rows are one fault.
They were run for [paths repaired before uniterm sees
them](20261224-paths-repaired-before-uniterm-sees-them-can-open-another-file.md), on 2026-12-28.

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

## Sweep triage on 2026-12-30: needs design

Nothing was built or run. The rows marked as run on a real surface come from 2026-12-28.

### Trace

At the pinned commit, `path_chars` in `src/config/url.zig`, lines 39 to 41, is `\w` and a set of ASCII marks. `\w`
takes letters and digits of any script, so an accented letter does not cut a path. An emoji, `°`, `→`, U+FFFD, `,`, and
`'` are not in the set. No Ghostty patch in `ThirdParty/ghostty-patches` changes the pattern. Upstream's own test at
lines 464 to 467 expects `/tmp/foo bar,baz` to link as `/tmp/foo bar`.

uniterm gets only the link's text, so `TerminalLinkTarget.classify` cannot tell that the path was cut.

### Recorded decisions and tests

No Decision Log entry or ADR says where a printed path ends. ADR-19 C1, lines 30 to 32, does not cover the cuts in the
table above, since the screen still holds the characters that follow each one. It may cover the byte FF being drawn as
U+FFFD, but not the cut there.
`testCommandHoverAndClickReportTheLinkTextAsPrinted` in `TerminalSessionIntegrationTests.swift`, line 1899, uses only
ASCII paths that the pattern takes whole.

### Notes on the options

- Option 2 needs the text after the link, which the open action does not carry. A path followed by a comma or a closing
  quote in a sentence also goes on without a space, so those clicks would be refused unless the rule excepts them.
- Option 3 does not reach `,` or `'`, which are ASCII. A pattern that takes every symbol also takes U+FFFD. A click on
  `a` + the byte FF would then open the file really named with U+FFFD, unless uniterm refuses it. That is the call the
  other bug describes. Box-drawing characters are symbols too, so a path against a table border would take the border.

Recommendation: option 3, for emoji and for symbols and punctuation outside ASCII, without box-drawing characters. It
is the one option that opens the printed file. Take U+FFFD into the link, so that it names the whole printed
text, and settle whether it then opens together with the other bug.

## Critique 2026-12-30

A second reading upheld the report. It read uniterm's code, the specs, and `url.zig` at the pinned commit, and ran the
pattern in Ruby's Onigmo with one lookbehind removed from the bare relative branch. Ghostty uses Oniguruma, so a result
for U+200D may differ. No real surface was tried.

Two design calls for a wider pattern, which the triage above leaves out:

- Closing punctuation. Widening breaks links that are exact today. `‘/tmp/x.txt’`, `“/tmp/x.txt”`, `/tmp/x.txt…`,
  `/tmp/x.txt。`, and `（/tmp/x.txt）` each link the path alone now, and take the closing mark once widened.
  `/tmp/a.txt→/tmp/b.txt` joins two correct links into one, and `/tmp/dir — moved` becomes one link. The same marks
  occur inside names, so no rule is right for both.
- Joined emoji. A name with two emoji joined by U+200D still cuts at the joiner. When the pattern takes U+200D,
  `classify` refuses the link as `.format`, in `isShowable` of `TerminalLinks.swift`. `TerminalLinkTargetTests.swift`,
  lines 117-122, asserts that refusal for U+200B.

Corrections to the triage above:

- "The one option that opens the printed file" is too strong. A comma, an apostrophe, and `Copy (2)` stay cut under
  option 3. Those are three of the five kinds the `Reach:` line names.
- The rest of a cut path can be a link too. `/tmp/50°/c.txt` also yields `/c.txt`, a path at the root.
  `/tmp/Copy (2)/c.txt` does so even with a wider pattern.
- The set of characters is repeated in both lookaheads and both patterns for a segment with a space, at lines 51-64 of
  `url.zig`. A change to `path_chars` alone is not the whole patch.
- Upstream's tests expect a stop at a comma, for `/tmp/foo bar,baz` and `src/foo.c,baz.txt`. They are Ghostty's tests
  and no contract of uniterm's. A change for a comma breaks them.

On whether it is a bug: the hover rule limits what a click may open, and does not say a shortened path is right. ADR-19
C1 leaves out a loss inside uniterm. Counting the linked libghostty as part of uniterm is the critic's reading, and
nothing records it.

The paths-repaired bug bears on U+FFFD only. A pattern that takes U+FFFD makes that bug's text case reachable. The
other characters do not depend on it.
