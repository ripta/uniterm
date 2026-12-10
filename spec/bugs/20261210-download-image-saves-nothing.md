# Download Image in a browser page's context menu may save nothing

**Status:** open
**Validation:** not confirmed; traced through the code and the specs. No run chose the item, and the outcome is
WebKit's.
**Found:** 2026-12-10, while writing hand-check guides

## Observed

A right-click on an image in a browser page shows WebKit's **Download Image** item. By the specs, choosing it saves no
file and shows no download segment. This is the flaw Download Linked File had until 2026-11-29.

The two records disagree on how sure this is:

- `spec/proposals/UTERM-005-browser-applet.md:986-987` says Download Image "is WebKit's own and may not reach the
  download delegate, since that route has no public hook. It is unproven."
- The same file's Decision Log entry of 2026-11-29, at line 1769, says "Download Image has the same flaw and is not
  changed." `spec/bugs/20261128-download-linked-file-saves-nothing.md:74` says the same.

No open bug tracked it. The linked-file bug closed as fixed and left this half behind.

## Cause

`BrowserWebView.takeOverDownloadLinkItem` in `Packages/UnitermKit/Sources/BrowserApplet/BrowserWebView.swift:198-216`
looks for one item, `WKMenuItemIdentifierDownloadLinkedFile`. `willOpenMenu` at lines 188-193 rewrites the new-window
items and that one item, and nothing else. Download Image keeps WebKit's own action.

`BrowserTab` adopts a download in three places: the navigation delegate's two hooks at `BrowserTab.swift:1661` and
`:1667`, and its own `downloadLinkedFile` at `:1766`. A download that WebKit starts from its own menu action starts no
navigation and passes none of them. So it gets no delegate and no destination. That is the cause the linked-file bug
proved for its item. It is not proved for this one.

## Repro

Not run.

1. Open a page that shows an image, from a local server.
2. Right-click the image and choose **Download Image**.
3. Expected: the image lands in the browser's downloads folder, with the download segment and a status message.
   Actual, by the specs: no file, no segment, and no message.

A UI test settles it. `BrowserPageUITests/testDownloadLinkedFileSavesThroughTheBrowsersDownloads` is the model. The
same test must read the item's identifier from the running menu, since no file in the repo names it.

## Fix

A design call, once a run confirms the flaw. The options match the linked-file bug's:

- Replace the item with the browser's own Download Image. A script in a client world finds the image under the
  click, and `BrowserTab` starts the download with `WKWebView.startDownload(using:)` and adopts it. The user chose
  this route for Download Linked File on 2026-11-29. `LinkUnderPoint.script` in `BrowserWebView.swift:74-86` matches
  `a[href]` and `area[href]` only, so the lookup needs an image case. The linked-file limits would carry over: an image in a frame of another origin is not found, and the
  download sends no `Referer`. An image with a `blob:` or `data:` address needs its own answer.
- Remove the item from the menu. The user saves an image another way. The menu loses an item users expect.
- Implement the private `_webView:contextMenuDidCreateDownload:` and adopt the download there. The user turned this
  down for the linked file.

Whatever is chosen, UTERM-005 line 986 and line 1769 should end up saying the same thing.
