# Download Linked File in a browser page's context menu saves nothing

**Status:** open
**Estimate:** small once the design is chosen. It needs a design call on private WebKit API.

## Observed

A UI test right-clicks a link on a page from a local server and chooses **Download Linked File** from WebKit's context
menu. No file reaches the browser's downloads folder, and none reaches `~/Downloads`. No download segment shows. The
test is `BrowserPageUITests/testDownloadLinkedFileSavesThroughTheBrowsersDownloads`. It holds the save assertion in
`XCTExpectFailure`, so it fails once the bug is fixed.

## Cause

uniterm takes a download only from the navigation delegate's two download hooks
(`Packages/UnitermKit/Sources/BrowserApplet/BrowserTab.swift`, the two `adopt(download)` calls). Each makes
`BrowserDownloads` the download's delegate, and only then does `decideDestinationUsing` pick a folder.

Download Linked File starts no navigation, so neither hook runs. WebKit makes the `WKDownload` without telling uniterm.
It never gets a delegate or a destination, and saves nothing. As far as is known, WebKit hands this download to a
private UI-delegate method, `_webView:contextMenuDidCreateDownload:`. The public SDK headers do not list it, so the
selector is not confirmed.

UTERM-005's M6 As built already calls this route unproven, with no public hook.

## Options

- Implement the private `_webView:contextMenuDidCreateDownload:` and adopt the download there, marking the click as
  the user's as the new-tab menu items do. It relies on private API that may change between macOS releases.
- Remove Download Linked File from the context menu, the way the menu's new-window items are already rewritten
  (`NewTabMenu.rewrite` in `BrowserWebView.swift`). The user saves a linked file another way.
- Replace the item with uniterm's own Download Linked File, which starts the download through a public call such as
  `WKWebView.startDownload(using:)` with the link's URL, and adopts it.
