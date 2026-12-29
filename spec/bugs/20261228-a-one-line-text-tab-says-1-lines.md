# A one-line Markdown file says "1 lines", and a one-character file "1 characters"

**Status:** open
**Validation:** traced through the code. A test in the repo asserts "1 lines"

## Observed

A rendered Markdown file with one line shows "1 lines" in the status bar. A text file with one character shows
"1 characters".

## Expected

The singular for a count of one. The text viewer's own find line already says "1 match", and the data viewer now says
"1 row". See [the data viewer's bug](20261223-a-data-pane-with-one-row-says-1-rows.md).

## Cause

`bodySegments` in `Packages/UnitermKit/Sources/TextViewerApplet/TextViewerApplet.swift` writes both nouns in the plural
for every count.

## Fix

Pick the noun by the count. `TextAsideLoadTests` asserts "1 lines", so that expectation changes. It uses the text to see
which file loaded, not to settle the wording.
