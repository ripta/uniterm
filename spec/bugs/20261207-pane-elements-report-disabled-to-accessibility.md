# Every element inside a pane may report Disabled to accessibility

**Status:** open
**Estimate:** unknown until the cause is found.
**Triaged:** 2026-12-07 (not reproduced as pane-wide; sidebar rows unchecked; see investigation notes)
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

## Investigation notes

Triaged 2026-12-07. The outcome is inconclusive.

- A repo-wide search of the app and package sources finds no `setAccessibilityEnabled`, no `isAccessibilityEnabled`
  override, and no `isEnabled = false` on a pane frame, pane host, or text viewer view. The `isEnabled` writes are all on
  individual controls.
- The pane-wide claim looks wrong for AppKit controls. `QuestionsUITests/testAnErrorShowsOnLeavingTheFieldAndClearsAtOnce`
  reads `isEnabled` on the form's OK button inside the main window. It asserts false while the form is invalid, then waits
  for true after the form passes. That test passes on the current build (ran 2026-12-07, 1 test, 0 failures). A button
  inside an applet host reports enabled, so a Disabled ancestor does not force its descendants to Disabled.
- `BrowserUITests` line 86 and 87 also read false on the browser's back and forward buttons, which are correct for a
  fresh pane. They cannot tell the two readings apart.
- The text viewer's sidebar rows are plain `NSTextField(labelWithString:)` labels inside `NSTableCellView` rows
  (`ContentsSidebarView.swift` near line 147). A label has no `AXEnabled` of its own. XCUI may report such an element as
  not enabled. That would narrow the bug to XCUI's reading of static text, which the Fix section already suggests.
- Not done: no probe read `isEnabled` on a sidebar row, a find chevron with matches, or a terminal pane view. Doing so
  needs a UI test that prints those values, and triage may not add test code to the source tree.

Next step for whoever fixes it: add a short UI test that opens a PDF with an outline and logs `isEnabled` for a
sidebar row, a find chevron with matches, and the pane's terminal. Then close the bug as XCUI's reading of labels, or
as a real defect with its owner named.
