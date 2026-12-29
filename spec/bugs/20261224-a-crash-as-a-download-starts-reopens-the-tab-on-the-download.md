# A crash as a download starts reopens the tab on the download

**Status:** open
**Observed:** 2026-12-24
**Estimate:** medium; open design decisions: how to get a history record without the download's address, and whether a
window under 1 ms is worth that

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

## Triage on 2026-12-29

Run in the VM with temporary package tests, removed afterwards. Each ran a download whose body the server held back.

- The window is the time from the download having a file to the web view dropping the address. It lasted 0.4 to 0.9 ms
  in 10 runs. A crash has to land inside it. A page busy in script did not make it longer.
- Crash inside the window, then Reload on the stopped tab: the download was requested again in 5 of 6 runs. The first
  download kept running, so two files downloaded. The tab's web view was blank.
- Crash inside the window, then close and reopen: the download was requested again in most runs. The tab was blank,
  with the page's title and Back still available. It stayed blank after the download finished. Reload brought the page
  back.
- Close and reopen inside the window with no crash did the same in a test that answers the close question at once. In
  the app the question about the running download waits for the user, so the record is read after the window. This last
  step is traced, not run.
- A crash, Reload, or close after the window requested nothing again.

### Is it a bug?

Yes, but a very rare one. UTERM-005 says Reload rebuilds the view from "the tab's URL and its last
`interactionState`", "so the tab keeps its history", and that a download "keeps running" through a stop. A reopened tab
returns "with its Back history". The history is kept, but the tab shows a blank page under the old page's address, and a
second copy of the file downloads. "Restore repeats a side-effecting GET" in UTERM-005 accepts a repeated GET for a
restored page. It does not cover this, since the download is not the tab's page. The case for leaving it is the window:
it needs an unrelated crash within a millisecond.

### Design

Returning to the page without a second request is the right behavior. It is what happens after the window. Getting a
record without the address is the open part. The record is WebKit's opaque data.

1. Keep a record read before the load, and use it once the response becomes a download. A read at the navigation action
   of a link click did not hold the address. A read at the action of a typed load did, so that one is taken in `load`.
   It adds a history read to each page load. Back, forward, reload, and redirects were not tried.
2. Use the last record read. It adds no read. It may be older than the history, and it may itself hold the address.
3. Leave it. Won't fix is the user's call.
