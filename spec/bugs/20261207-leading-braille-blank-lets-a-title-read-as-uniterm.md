# A leading braille blank lets a pane title read as uniterm on the status bar

**Status:** open
**Estimate:** small for U+2800 and U+FFFC alone, medium with the same-class bypasses. Two non-trivial decisions:
whether a leading right-to-left letter that reorders the bar line joins this fix and how, and whether Cyrillic
look-alike letters join it and how. Triage judged the fix trivial, and the 2026-12-07 sweep's critic disputed it (see
"Sweep critique").
**Observed:** 2026-11-29, as a "Left open" item of UTERM-047 M1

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

## Triage

Triage run on 2026-12-07. The bug still reproduces by trace. `readsAsHost` sends U+2800 through the `default` branch of the category switch, since it is an `otherSymbol` and is neither whitespace nor default-ignorable. It stays in the drawn text. `hasPrefix("uniterm")` then fails. A script source's name takes the same path, so one fix covers both callers.

Existing tests: `testReadsAsHost` and `testReadsAsHostThroughBlankAndInvisibleCharacters` in `Packages/UnitermKit/Tests/StatusKitTests/StatusCenterTests.swift`. Neither has a braille blank case.

Which scalars draw blank. A probe in the scratchpad measured the ink of every scalar from U+0020 to U+1FFFF with Core Text on Helvetica, with system font fallback. It skipped whitespace, default-ignorable scalars, marks, format scalars, controls, private use, and unassigned code points, since the check already handles or ignores those. Only two scalars drew nothing: U+2800 and U+FFFC, the object replacement character. Both are `otherSymbol`.

Options, checked against the code:

- Name the blank-drawing scalars and treat them as spaces. This follows the existing shape of the check, which already special-cases the default-ignorable `otherLetter` as a separator. It is deterministic and adds no dependency. The probe shows the set is two scalars. It changes no title that draws visible ink.
- Skip every leading non-letter and non-number. It covers any blank glyph. It also changes the meaning for titles that draw ink, such as `> uniterm` or `/uniterm`, which would show as `Pane N`. That is an observable behavior change beyond this bug.
- Measure ink with Core Text. `StatusKit` imports only Foundation, so this adds a framework. The answer also depends on the font and on fallback, so a title would read as the host on one machine and not on another.

The first option is the complete fix. The second changes behavior beyond the bug. The third is not deterministic. No decision is left for the user.

Fix: in `StatusSource.readsAsHost`, append a space for U+2800 and U+FFFC, beside the whitespace branch. Update the doc comment to name the two scalars.

Regression test: add `"\u{2800}uniterm"`, `"\u{2800}\u{2800}uniterm: x"`, `"uniterm\u{2800}x"`, and `"\u{FFFC}uniterm"` to `testReadsAsHostThroughBlankAndInvisibleCharacters`. The leading cases fail on the current code. Add `"my\u{2800}uniterm"` to the false list in `testReadsAsHost`, which keeps the blank acting as a separator.

## Sweep critique

A design critic checked the triage estimate on 2026-12-07. It found one correction and two bypasses of the same check.

- U+FFFC must be dropped, not spaced. The bar's label is an `NSTextField` at the 11 point system font
  (`StatusBarView.swift` near lines 280 and 354). Rendered there, `"\u{FFFC}uniterm: hi"` and `"uni\u{FFFC}term: hi"`
  are pixel-identical to `"uniterm: hi"`. U+FFFC has no advance. Spacing it leaves `uni\u{FFFC}term` passing and turns
  `uniterm\u{FFFC}x` into `Pane N`. U+2800 has an advance, so spacing it is right. The tests need `uni\u{FFFC}term`
  as true and `uniterm\u{FFFC}x` as false. The critic's ink sweep at the bar's real font, U+0020 to U+3FFFF, again
  found only these two scalars.
- A leading right-to-left letter reorders the line. The title `"\u{05D0} uniterm"` with the message `hello` draws as
  `uniterm: hello א`. `readsAsHost` returns false, since it compares logical order and the bar draws visual order.
  `StatusText.bounded` strips only bidi controls. UTERM-047 near line 332 says no pane line on the bar reads as plain
  `uniterm`, whatever the title holds. The options: force left-to-right on the bar label, reject a title whose first
  strong character is right-to-left, or leave it out of this bug.
- Cyrillic look-alikes pass. `"un\u{0456}t\u{0435}rm"` returns false, and NFKD does not fold confusables. The glyphs
  differ by about 0.1 point of advance at 11 points. The doc comment claims the check folds "look-alike forms". The
  options: a small map for the letters of `uniterm`, a vendored confusables table, or leave it out of this bug.
- `historyLabel` in `StatusMessage.swift` near line 120 also calls `readsAsHost`. All callers change together.
