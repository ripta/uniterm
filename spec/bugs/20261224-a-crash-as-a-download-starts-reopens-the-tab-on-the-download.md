# A crash as a download starts reopens the tab on the download

**Status:** open
**Observed:** 2026-12-24

## Observed

A link starts a download. For a moment, the tab still counts the download's address as a page on its way. When the
page's process dies in that moment, closing and reopening the tab asks the server for the download again. The tab does
not return to its page. The moment is short, and it also takes a crash.

A close in that moment without a crash was not tried. Neither was Reload on the stopped tab.

## Cause

`replaceWebView` and `currentInteraction` in `Packages/UnitermKit/Sources/BrowserApplet/BrowserTab.swift` keep the
history record that WebKit gives them. WebKit's record still holds the address until it reports that the load became a
download.

## Repro

Seen in package test probes. Load a page, open an address that the server holds as a download, and end the content
process as soon as the download has a file. Close the tab and reopen it. Expected: the page loads. Actual: the
download's address is requested again.

## Fix

It needs a design call.

1. Drop an address still on its way from the kept record once it belongs to a download. The tab returns to its page.
2. Keep WebKit's record as it is. The download starts again on the reopen.
