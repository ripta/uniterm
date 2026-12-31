# A one-line Markdown file says "1 lines", and a one-character file "1 characters"

**Status:** open
**Purpose:** the status bar segment tells the reader how big the shown document is, as a phrase to read.
`spec/proposals/UTERM-007-text-viewer-applet.md:134` gives the applet status bar segments, and the doc comment of
`testAREADMERendersInTheLightAndDarkThemes` in `UITests/TextViewerUITests.swift` says "the status bar reports its line
count".
**Reach:** anyone who opens a one-line Markdown file sees "1 lines". "1 characters" needs an RTF or Word document
whose decoded text is one UTF-16 unit, which is much rarer. The viewer does not open plain `.txt` files.
**Estimate:** small; no open design decisions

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

## Triage notes

Traced on 2026-12-30, with no new run. `testMarkdownOverMarkdownTakesOverWhenTheNewPageRendersAndTheOldViewCloses` in
`TextAsideLoadTests.swift` asserts "1 lines" at line 303 for the one-line file `# Second page`, and the sweep's baseline
package tests were green. "1 characters" is read in `bodySegments`, not run. No package test asserts a character count
segment.

No ADR or Decision Log entry asks for a fixed plural. `spec/proposals/UTERM-068-browser-content-blocking.md:345`, an
As built note, has another surface's detail read "in the singular for a count of one". Code does the same in
`TextViewerModel/FindModel.swift:109`, `DataViewerApplet/DataViewerNotices.swift:18`, and
`StatusKit/StatusProducer.swift:99`.

The noun is the only choice: "line" or "character" for exactly one, and the plural otherwise, zero included.
