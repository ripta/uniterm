# Long tab titles can push the adopt request's buttons or the Give Group menu out of view

**Status:** open
**Validation:** not confirmed on screen; found by code trace during the UTERM-081 M2 review. No test drew a long list.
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

## Workarounds

Deny the request, close the tabs with long titles, and let the controller ask again.
