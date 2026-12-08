# A leading braille blank lets a pane title read as uniterm on the status bar

**Status:** open
**Estimate:** small; one decision, how the host check tells which characters draw nothing.
**Observed:** 2026-11-29, as a "Left open" item of UTERM-047 M1
**Validation:** confirmed by running a copy of `readsAsHost` with `swift` on 2026-12-07. `"\u{2800}uniterm"` returned
false, while `"\u{3164}uniterm"`, with a Hangul filler, returned true.

## Observed

The status bar shows `label: text`. A pane's label is its title, which a program in a terminal can set. A title that
reads as `uniterm` would pass for the host, so the bar shows the pane's kind or `Pane` and its ID instead. The check is
`StatusSource.readsAsHost` in `Packages/UnitermKit/Sources/StatusKit/StatusMessage.swift` near line 76. Its callers
are `PaneStatusHost.swift` near line 34 and `StatusBarContent.swift` near lines 152 and 158.

The check drops marks and default-ignorable code points, and turns whitespace into spaces. It then trims and compares
the start with `uniterm`. U+2800, the braille blank, is an `otherSymbol`. It is neither whitespace nor
default-ignorable, so it stays in the text, and the prefix no longer matches. A title of U+2800 then `uniterm` draws as
a blank and `uniterm`, and the bar shows it as the label. UTERM-047 near line 516 names this case. No Unicode property
names the characters that draw blank.

A script source's name goes through the same check near line 158, so a script name with the same prefix shows bare too.

## Fix

The check needs to treat a blank-drawing character as a separator. Options:

- Keep a short list of known blank glyphs outside the Unicode properties, such as U+2800, and treat them as
  whitespace. This is cheap, and it misses any glyph not on the list.
- Skip every leading character that is not a letter or a number before the compare. This covers any blank glyph, and
  also treats a title such as `>uniterm` as the host.
- Measure each leading glyph's ink with Core Text and drop the ones that draw nothing. This follows the comment's "as
  it draws" most closely, and costs a font lookup on each title change.

## Repro

Run `printf '\e]2;\xe2\xa0\x80uniterm\a'` in a terminal pane, then make the pane post a status message. Expected: the
bar labels it `Terminal` or `Pane N`. Actual by the check: the bar labels it with the title, which reads as `uniterm`.
