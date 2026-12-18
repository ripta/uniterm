# A leading braille blank lets a pane title read as uniterm on the status bar

**Status:** fixed 2026-12-10
**Estimate:** small for U+2800 and U+FFFC alone, medium with the same-class bypasses. Two non-trivial decisions:
whether a leading right-to-left letter that reorders the bar line joins this fix and how, and whether Cyrillic
look-alike letters join it and how. Triage judged the fix trivial, and the 2026-12-07 sweep's critic disputed it (see
"Sweep critique"). The 2026-12-10 triage agrees with the critic: needs-design for the two decisions. The U+2800 and
U+FFFC part alone is small and trivial. That part landed on 2026-12-10. See "Partial fix". The two decisions keep the
bug open.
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

## Second triage, 2026-12-10

The bug still reproduces by trace. `readsAsHost` in `StatusMessage.swift` lines 76 to 111 is unchanged since the first triage. U+2800 and U+FFFC still fall through to the `default` branch and stay in the drawn text. No test or spec change since 2026-12-07 settles the critique's two open questions. No proposal Decision Log or ADR names them. A search of `spec/` finds no mention of the check outside this bug, UTERM-047's report, and UTERM-042, which is unrelated.

The core fix is trivial and has a regression test. Drop U+FFFC, since it has no advance. Space U+2800, since it has one. The leading cases fail today.

The fix is still `needs-design`. Two decisions stay open, and each has a concrete reason from the critique that holds in the code:

- A leading right-to-left letter reorders the bar line. The check compares logical order. Options differ in observable behavior, so picking one is a judgment call.
- Cyrillic look-alike letters pass. NFKD does not fold confusables. The options are a small map, a vendored table, or leaving it out.

Neither fix has a regression test that fails today without first choosing the behavior. The caller should split the U+2800 and U+FFFC fix from these two if the user wants it landed alone.

## Partial fix, 2026-12-10

The braille blank and the object replacement character no longer get a title past the check. `readsAsHost` spaces
U+2800 and drops U+FFFC, as the critique asked. All three callers go through it, so a script source's name and the
history label are covered too. `StatusCenterTests/testReadsAsHostThroughSymbolsThatDrawNoInk` failed on the old code
in five cases and passes now. The repro above now labels the pane `Terminal` or `Pane N` by the check. It was not run
in the app.

Still open, and each needs the user:

- A leading right-to-left letter that reorders the bar line.
- Cyrillic look-alike letters.

## Fixed, 2026-12-10

The user settled the two open decisions: follow the Unicode standard for a right-to-left title, and add a look-alike
map by best practice.

- Right-to-left titles. A label with a right-to-left letter is wrapped in a first-strong isolate, U+2068 to U+2069,
  as UAX #9 gives for text of unknown direction. The bar's line and each history row take the interface's direction,
  not the first letter's. So a Hebrew or Arabic title keeps its label, reads in its own direction, and leaves the
  colon and the text in place. The check reads such a title in the order it draws. So `א uniterm` shows as the
  pane's kind.
- Look-alikes. The check compares skeletons, as UTS #39 does. `HostLookAlikes.swift` holds the part of Unicode's
  confusables table, version 18.0.0, that can bear on the word: 474 characters. `scripts/make-host-look-alikes.py`
  writes it from `confusables.txt`. `rn` for `m`, a capital `I` drawn as `l`, and the Cyrillic and Greek letters are
  all covered. Either case reads as the name, as before.
- Tests. `StatusCenterTests/testReadsAsHostThroughLookAlikeLetters` and
  `testReadsAsHostWhenARightToLeftTitleDrawsTheNameFirst` failed before the fix, eight cases in all.
  `StatusBarContentTests/testARightToLeftTitleIsIsolatedInTheBarAndTheHistory` pins the isolate.
  `StatusBarUITests/testARightToLeftTitleKeepsItsPlaceAndALookAlikeTitleShowsAsTheKind` sets five titles from a
  real terminal and keeps a screenshot of each bar, and of the history rows, for review.

A review of the first cut found a way past it. `א - uniterm` still drew the name first, since punctuation or a digit
before the last left-to-right run draws to that run's right. The first cut compared whatever followed the last
right-to-left letter, so the dash hid the name. It also took a title's direction from letters only, and Hebrew
punctuation sets it too. The check now asks Core Text for the order an isolated label draws in, and compares that.
Core Text lays out the bar's text as well. `testReadsAsHostWhenARightToLeftTitleDrawsTheNameFirst` holds those
cases, with expected values worked through UAX #9 by hand. Seven of its cases failed on the first cut.

Seen on screen, in the UI test's kept screenshots: a Hebrew title and an Arabic title with a digit each keep their
label, with the colon and the note after it, on the bar and in a history row. The three titles that draw the name
first show as `Terminal`.

Limits. The right-to-left ranges are the default ones of UAX #9. They only decide whether Core Text is asked, and
which labels get an isolate. The screenshots show no raw title that draws the name first, since the check replaces
each one. Nobody who reads a right-to-left script has reviewed the screenshots.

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
