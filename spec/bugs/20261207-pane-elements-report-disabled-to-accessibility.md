# Every element inside a pane may report Disabled to accessibility

**Status:** open
**Estimate:** unknown until the cause is found.
**Observed:** 2026-11-08, during the UTERM-007 M4 work on the text viewer's contents sidebar
**Validation:** not confirmed. No code sets `isEnabled` false or overrides accessibility enablement on a pane's views.
Confirming it needs the running app or a UI test.

## Observed

UTERM-007's As built block near line 690 says every element inside the text viewer pane reports Disabled in the UI
hierarchy. The sidebar's rows report it too. The report `spec/reports/20261108-uterm-007-m1-m4-text-viewer-applet.md`
near line 493 says the whole pane subtree did so before M4. The cause was not found.

The only `isEnabled` writes in `Packages/UnitermKit/Sources/TextViewerApplet` are the find bar's chevrons, in
`FindBarView.swift` near line 130. No source file calls `setAccessibilityEnabled` or overrides
`isAccessibilityEnabled`. Since the report calls it pane-wide, the cause may sit in the pane frame, not in the text
viewer.

No UI test asserts that an element inside a pane is enabled. The passing `isEnabled` checks are on menu items and on
panels outside the panes. Two checks in a pane assert disabled: `TextViewerUITests.swift` lines 1182 and 1183, for the
find chevrons. If the whole pane reports Disabled, those two checks cannot fail.

A person using VoiceOver would hear every control in a pane as dimmed.

## Fix

Find the cause first. Read `AXEnabled` on a sidebar row, a find chevron with matches, and a terminal pane's view, with
Accessibility Inspector or a UI test. If only plain groups report Disabled, that may be XCUI's reading of views with no
`AXEnabled` value, and the bug narrows to the controls that should report enabled.

## Repro

Open a PDF with an outline in the text viewer, and show its contents. Print `app.debugDescription` from a UI test, or
inspect the sidebar row with Accessibility Inspector. Expected: the row and an active find chevron are enabled.
Reported: every element in the pane reads Disabled.
