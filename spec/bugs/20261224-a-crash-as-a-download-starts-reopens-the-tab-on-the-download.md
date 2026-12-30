# A crash as a download starts reopens the tab on the download

**Status:** fixed 2026-12-30
**Fixed:** 2026-12-30
**Observed:** 2026-12-24
**Estimate:** medium; one open design decision: which history record stands in while a load turns into a download.
A record read before each load is the complete fix, and it adds a history read to every page load.
`BrowserDescribeCostTests` counts those reads, and its save test would see one more. The last record read adds no
read, and can be stale or hold the address. Whether a window under 1 ms is worth either is the user's call.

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

## Fix on 2026-12-30

Design option 1, as the user chose: the tab keeps the record from before a load, and uses it while the load turns into
a download.

Two probes in the VM, removed afterwards, settled the open parts:

- The window runs from the load becoming a download until the web view stops loading. It does not wait for the
  download's file, so a slow Downloads folder does not make it longer.
- Once the window ends, WebKit's record is the record from before the load, byte for byte. That held for a typed
  address, a redirect, and a link.
- The applet tells its host about the download inside the window, in the same call. The tests read the record there, so
  they do not race the window.
- Back to an address that now serves a download asked the server for nothing, so that route was not reached.

What changed:

- `BrowserApplet/BrowserTab.swift`: `load` and each main-frame navigation action keep the record when none is held.
  A commit drops it. From the load becoming a download until the web view stops loading, a read returns the kept
  record. That is one history read for each load.
- `BrowserAppletTests/BrowserDownloadRecordTests.swift`, new: the record as the download starts, for a typed address,
  a redirect, and a link, and a stop as the download starts followed by Reload. All four failed before the fix. The
  stop is the tab's own handling of a lost content process, called as the download starts, not a killed process.
- `BrowserAppletTests/BrowserDescribeCostTests.swift`: the save test counts its reads after the load, and a new test
  holds a load to one read, a redirect included.
- `BrowserAppletTests/BrowserHarness.swift`: the test host runs a closure inside each change report.

A tab stopped or closed as a download starts now comes back on its page, with its step back, and the server is asked
for the download once.

Left as it was: a same-document step made while the load is on its way is not in the kept record, so a stop in the
window comes back without that step.
