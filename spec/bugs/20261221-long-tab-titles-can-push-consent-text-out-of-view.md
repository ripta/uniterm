# Long tab titles can push the adopt request's buttons or the Give Group menu out of view

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Estimate:** medium; one design decision, settled by the user on 2026-12-29: Give Group asks first past 10 tabs or 800 characters
**Observed:** 2026-12-21, in the review of "Hand marked tabs to the group's owner, and say so"

## Observed

The adopt request row names every tab the act gives under each pane, and the Give Group menu item names them in its
subtitle. Both list every title in full. A group whose members hold many tabs with long page titles makes a very long
row and a very wide menu item. The row's Allow and Deny buttons, or the menu itself, may then sit out of view.

A browser tab's title is set by its page, so a page can make its own title long.

## Cause

`AdoptionRequestText.Member.tabPhrase` in `Packages/UnitermKit/Sources/WindowKit/AdoptionRequestText.swift` (line 39)
joins every title with no length limit. `AdoptionRequestText.text` (line 59) adds one such line under each pane, and
the Give Group subtitle (line 52) joins every pane's phrase into one line. `PaneFrameView.swift` line 1270 sets it as
the item's subtitle as is.

WindowKit has no length cap for consent text. Pane titles in the same row are unbounded too, so the row could already
grow with one long pane title. The tab lists make many long titles likely.

## Repro

Not run. A package test could build a request for a browser member with 50 marked tabs, each titled with 200
characters, and measure the row's text and the subtitle. A UI test would show whether the buttons stay visible.

## Fix

One design call: how the text stays bounded while it still names what Allow gives.

- Cap each title at a length, such as 60 characters with an ellipsis, and list every tab. The row still grows with the
  tab count.
- Cap each title and the count, such as the first 5 tabs and "and N more". The user no longer sees every tab named,
  which UTERM-081's consent decision asks for.
- Keep the text whole, and make the row scroll while its buttons stay pinned. The menu subtitle still needs a cap.

## Verification, 2026-12-28

A temporary package test in the VM drew both surfaces on a 1024 by 768 screen. It was removed afterwards. Parts of
the report above are wrong.

- **The Allow and Deny buttons stay in view.** The request is shown in the Pending Requests panel. Its detail text
  scrolls, and its buttons sit below the scroll view. With 50 titles of 200 characters the window stayed 720 points
  wide, the text scrolled inside 120 points, and Allow and Deny did not move.
- **One long title cannot do this.** Browser and terminal tab titles are cut to 80 characters before the consent text
  reads them, by `RunningLabel.clean` in `BrowserApplet.title(of:)` and `TerminalApplet.sanitized(_:limit:)`. Viewer
  tabs, which are not cut there, were not measured.
- **The Give Group item does not get wider.** AppKit wraps the subtitle. The menu was 312 to 316 points wide.
- **The Give Group item does get taller with the tab count.** 10 titles of 80 characters made a 294 point menu. 50
  titles of 200 characters made a 2954 point menu, shown 436 points high with a scroll arrow. The item's name and the
  first tabs showed. The other tabs and the next menu item were below the arrow.

So what remains is the menu item alone, when a group holds many tabs. Choosing the item gives the group at once, so a
user can give tabs whose names they have not scrolled to. Scrolling that menu and clicking it were not tried. No limit
on the number of tabs was found by a search for likely names.

## Open decision

UTERM-081 records, as the user's decision of 2026-12-15, that the request row and the Give Group subtitle name each tab
first.

- Keep every name and accept the scrolling menu. This closes the bug as by design.
- Cut each title shorter in the subtitle only. Every tab is still named, and the menu still grows with the tab count.
- Past some number of tabs, name the first ones and say how many more. This changes the decision above.
- Past some number of tabs, have Give Group open a confirmation that lists every tab in a scrolling view. Every tab is
  named and the buttons stay in view. It adds a step to Give Group.

## Workarounds

Deny the request, close the tabs with long titles, and let the controller ask again.

## Fix, 2026-12-29

The user chose, on 2026-12-29, that Give Group asks first for a long list, and that long means more than 10 tabs or a
subtitle of more than 800 characters. Ten titles of 80 characters made a 294 point menu, which fits. The length covers
viewer tab titles and pane titles, which have no bound.

- Up to both limits, the Give Group item names every tab in its subtitle and gives at once, as before.
- Past either limit, the subtitle reads "Gives 50 tabs in 1 pane. Asks first, and names each tab." Choosing the item
  shows a sheet that names every tab in a 200 point scrolling list above its buttons. Nothing is given until the user
  chooses Give Group there. Cancel takes Return and Escape.
- The tabs are read again after the answer. A list that changed while the sheet was up is shown again.
- The adopt request row is unchanged. Its text already scrolls above Allow and Deny.

UTERM-081 records that the Give Group subtitle names each tab. Past the limits the sheet now does that, and the
proposal's text was not changed.

Files: `AdoptionRequestText.swift` (`tabOffer`), `GiveGroupSheet.swift`, `MainWindowController+Layout.swift`
(`giveGroup`, `askThenGiveGroup`), `MainWindowController+Control.swift`, `MainWindowController.swift`,
`CloseConfirmation.swift`, and `docs/scripting.md`. Tests: `AdoptGroupTests`, `AdoptionRequestTextTests`, and
`GiveGroupSheetTests`. `testGiveGroupCountsTheTabsOfALongList` failed before the fix, on a subtitle that named all 50
tabs.
