# A controller may pause a page whose pop-up chain still shares its page group

**Status:** open
**Validation:** not confirmed; traced in code during the UTERM-080 review, not run.

## Observed

Not observed in a run. A design critic found it while reviewing UTERM-080.

A pause freezes every page of the paused page's page group. A pop-up shares that group with the page that opened it.
So a controller may not pause a page that has a pop-up, or one that is itself a pop-up. The check that enforces this
looks only one hop along the opener relation.

## Cause

`requireIsolatedPageGroup` in `Packages/UnitermKit/Sources/BrowserApplet/BrowserApplet+Debug.swift` treats a tab as
related when another tab's `opener` is it, or when its own `opener` is another tab. It does not follow the chain.

`BrowserTab.opener` is weak. Say tab A opens pop-up B, and B opens pop-up C. Once B closes and is released, C's
`opener` is nil, and no tab names A as its opener. The check then lets a controller pause A. If C still shares A's page
group, the pause freezes C, a page that belongs to no controller.

Whether B's release breaks the link, and whether C stays in A's page group after B closes, is not traced.

## Repro

Not run. A UI or package test would open A, open B from A, open C from B, close B, and then ask a controller to pause A.
Expected: the pause is refused. Suspected actual: it is allowed, and C's timers stop.

## Fix

Follow the relation through every hop, and keep the link when an intermediate tab closes. Design call: either keep a
strong record of each tab's page-group root, or ask WebKit which pages share the group. UTERM-080 needs the same chain
for its fallback when a content process id is unknown, so the two could share one helper.
