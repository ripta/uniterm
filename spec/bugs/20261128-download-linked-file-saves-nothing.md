# Download Linked File in a browser page's context menu saves nothing

**Status:** fixed 2026-11-29
**Fixed:** 2026-11-29
**Estimate:** medium; one non-trivial design decision. It is how uniterm takes over WebKit's Download Linked File: private
`_webView:contextMenuDidCreateDownload:`, a replaced menu item, or a removed item. See "Triage 2026-11-28".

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

## Triage 2026-11-28

Reproduced. `make test-app-select UI_TESTS='BrowserPageUITests/testDownloadLinkedFileSavesThroughTheBrowsersDownloads'`
passes through its expected failure: no `linked-file.txt` reaches the test's downloads folder.

What the code and the SDK show:

- No ADR speaks to private API use. The 2026-11-06 ADR candidate in UTERM-005's Decision Log ("shipping code uses no
  private WebKit or AppKit API") was declined, so no rule forbids it. The product already reads one private property,
  `_webProcessIdentifier`, behind `responds(to:)` in `WebContentProcess.swift`.
- `WKWebView.startDownloadUsingRequest:completionHandler:` exists in the macOS SDK's `WKWebView.h` (macOS 11.3 and
  later), so the replace option has a public download call.
- `_webView:contextMenuDidCreateDownload:` is absent from the SDK headers. Nothing local confirms the selector exists, so
  option one needs a probe first.
- The menu item can be found the way `NewTabMenu.rewrite` finds new-window items, by its identifier. The identifier for
  the download item was not read from a running menu in this triage and must be confirmed.
- The replace option needs the link's URL at menu time. WKWebView offers no public hit-test on macOS, and
  `willOpenMenu` carries only the event. The URL would come from a script hit-test at the click point, which is
  asynchronous and has to handle frames and shadow DOM. It must also work for Download Image, which has the same flaw.

Decision: which of the three options. Each is observably different. The private selector is unconfirmed and may break
on a macOS update. Replacement needs a hit-test mechanism and may name files differently from WebKit. Removal drops a
menu item users see. No option is clearly best, so the user decides.

## Triage 2026-11-29

Still reproduced: the UI test passed through its expected failure. The user chose to replace the item with the
browser's own Download Linked File.

The regression test is the same UI test with the expected failure removed. It failed before the fix with "no
linked-file.txt in the test's downloads folder". It passes now, and it checks the contents, the quarantine mark, the
status message, and that the page stays.

Fix note: `BrowserWebView.willOpenMenu` takes over the `WKMenuItemIdentifierDownloadLinkedFile` item. A script in a
client world finds the link under the click, through open shadow roots and same-origin frames. `BrowserTab` starts the
download with `WKWebView.startDownload(using:)` and adopts it. A link in a frame of another origin is not found, and the
tab posts "No link was found where you clicked." The download sends no `Referer`, so a site that checks it may refuse.
Download Image has the same flaw and is not changed.
