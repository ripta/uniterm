# The user's first scroll on a newly opened pop-up may be lost

**Status:** by-design 2026-12-29
**Resolution:** the wheel went to the tab bar, which was under the pointer. "The tab bar is hidden when only one tab is
open" (`spec/proposals/UTERM-005-browser-applet.md`, Tabs), so a page's first pop-up shows the bar and moves the page
down. The pop-up's page takes a wheel as any other page does.
**Estimate:** size not known, since the cause is not found; open: a hand check on real hardware, then where a fix goes

## Observed

In UI tests on 2026-12-20, a wheel sent with XCUITest to a freshly opened browser pop-up, before any click reached it, did
not reach the page in 6 of 6 tries. That held whether the page waited in a dialog or not. In the run that watched for it,
the page saw no pointer move either. After a click on the pop-up, the same wheel arrived every time, 9 of 9.

## Cause

Unknown. A program's scroll sent before the page commits its first frame is dropped by WebKit, which `BrowserInputTests`
documents. These wheels came after the page had loaded, so that may not be the whole story. It may also be how XCUITest
moves the pointer in the VM, and not something a person's mouse would show.

## Repro

1. Open a pop-up from a page with `window.open`, and select it.
2. Without clicking in it, scroll over the page with a real mouse or trackpad.
3. Expected: the page scrolls. Seen in the VM: no wheel event reaches the page.

## Reproduced 2026-12-28

A temporary UI test in the VM scrolled a page with XCUITest and counted the `wheel` and `mousemove` events the page
heard. Each row is one run of one case. The probe was removed afterwards.

| How the page was shown                                    | Before any click in it  | After a click in it     |
|-----------------------------------------------------------|-------------------------|-------------------------|
| The first page of a new browser pane                      | wheels arrive, and moves | wheels arrive          |
| A new tab opened with Command-T                           | wheels arrive, and moves | wheels arrive          |
| A Command-T tab, after a click in another tab's page      | wheels arrive, and moves | wheels arrive          |
| A pop-up from a `target=_blank` link                      | 3 wheels lost, no moves  | wheels and moves arrive |
| That pop-up, after switching to the opener's tab and back | 3 wheels lost, no moves  | wheels and moves arrive |
| A pop-up from `window.open`                               | 3 wheels lost, no moves  | wheels and moves arrive |

So the loss is tied to a pop-up's web view. It is not the way XCUITest moves the pointer alone, since the same driving
reaches the other pages. It is not an earlier click in another page either. Showing the tab again does not clear it, and
each wheel came seconds after the page's text could be read. Whether a person's mouse or trackpad shows it is still not
checked.

The pop-up web view is built in `BrowserApplet.insertPopup` from the configuration WebKit passes to
`webView(_:createWebViewWith:for:windowFeatures:)` in `BrowserTab`.

## Fix

First check by hand on real hardware whether a person's scroll is lost. If it is not, this is a fact about XCUITest in the
VM, and it belongs in a test's doc comment, not in a bug.

## Triage 2026-12-29

A temporary UI probe in the VM counted the `wheel` and `mousemove` events each page heard. It was removed afterwards.

| Case                                                              | Wheel under a still pointer | After a hover 40 points away, no click |
|-------------------------------------------------------------------|-----------------------------|----------------------------------------|
| A pop-up from a `target=_blank` link 200 points down the page     | arrives, with moves         | arrives                                |
| A same-tab link to the same page                                  | arrives, with moves         | arrives                                |
| A Command-T tab loaded under a pointer left on the page           | arrives, with moves         | arrives                                |
| A pop-up from a `target=_blank` link at the top of the page       | lost, no moves              | arrives, with moves                    |

In the last case the link's frame was at y 126 to 144 with the page's top at y 110. The click left the pointer at y 135.
The pop-up was the pane's second tab, so the tab bar appeared and the page's top moved to y 138. The pointer was then on
the tab bar, 3 points above the page. A wheel goes to what is under the pointer, so the page heard nothing. A hover onto
the page, with no click, was enough.

The 2026-12-28 cases fit this. Its pop-up fixtures held their link in the first paragraph of the page. Its Command-T
cases reported moves, so the pointer was hovered onto the page first. A switch to the opener's tab and back is a click
on the tab bar, which leaves the pointer there.

A person sees the same thing only with the pointer in the top 28 points of the page when the pane's first pop-up opens.
