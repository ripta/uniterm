# UTERM-080: Accessibility Answers While a Page Waits in a Dialog

**Status:** implemented
**Created:** 2026-12-10
**Updated:** 2026-12-21

## Dependencies

- UTERM-078 M2, for M4 only. Pages cannot enter fullscreen until it lands.

## Impacts

- UTERM-078 — "What happens to a blocked page in fullscreen?" relies on its "What ends a fullscreen when uniterm or the
  user asks, and the page does not answer?" and its 10 s bound. M4 changes that decision: the bound never offers Replace
  Page or End Page for a page whose process serves another tab's dialog. UTERM-078 marks the decision as superseded in
  part.
- UTERM-078 — "Which pages leave the tree?". A page in fullscreen moves out of `BrowserView`, so the rule cannot take it
  out of the tree. See the risk "A blocked page in fullscreen".

## ADR Deviations

None.

## Summary

A snapshot of the app returns while a browser page waits in its own dialog. The card answers alone, so a UI test and VoiceOver can read it.

## Motivation

A page called `confirm()` in a browser pane, and uniterm showed its dialog card over the page. A UI test then asked whether the card's note existed. The XCTest runner logged a snapshot fetch from testmanagerd with a 65-second wait, and the test's 1-minute allowance ended it first. The Light and Dark runs stopped at the same query. A UI spike on 2026-12-15 confirmed the bug and its cause, under "Facts checked on 2026-12-15". VoiceOver was not tried.

The likely cause is in `BrowserView.show(page:)`. It stacks the error page, the dialog card, and the pause view above the web view. The web view stays in the accessibility tree. While the page waits in `confirm()`, its content process does not answer, so a snapshot that asks the web view for its tree does not return. Nothing in `Sources/BrowserApplet` hides the web view from accessibility. `BrowserView` is itself an accessibility group.

Two UI tests avoid the query on purpose. See the doc comment on `testADialogInAControllersTabShowsTheControllerNoteLight` in `UITests/BrowserRemoteUITests.swift`. No test queries the card while the page waits.

The bug is filed as `spec/bugs/20261206-accessibility-stalls-while-a-page-waits-in-a-dialog.md`.

### Facts checked on 2026-12-15

A throwaway UI test opened a page in the user's own browser tab. The page called `confirm()`, and the test timed one
query for the card, `browser-dialog`, and its OK button. Each candidate sat behind a debug-only environment variable.
The test and the candidates are on the local branch `agent/discovery/uterm-080-spike`, as the seed of the regression
test.

| Change | Query before the dialog | Query while the page waits |
|---|---|---|
| None | 0.11 s | never returned; the test's 1 minute allowance ended it |
| The web view marked as not an element | 0.08 s | never returned |
| `BrowserView.accessibilityChildren` leaves out the web view while the card shows | 0.11 s | 0.165 s, card and OK found |
| The web view hidden while the card shows | 0.09 s | 0.162 s, card and OK found |

- The cause is confirmed. The web view in the accessibility tree is what stalls the snapshot.
- The existing pause-card UI test, `testAPausedPageShowsACardAndResumeClearsIt`, passed locally. Its queries for
  `browser-paused`, `browser-paused-resume`, and `browser-paused-controller` answered while the page was paused in the
  debugger, each within about 0.4 s. So a debugger pause does not stall the snapshot the way a dialog does.
- A page dialog while the page is fullscreen ends fullscreen at once, per UTERM-078's probe. The card then shows in the
  pane, never over a fullscreen page.
- `syncDialog` has 10 call sites in 9 functions, not 11. `BrowserApplet.close()` also hides the card directly, without
  `syncDialog`.

## Design Decisions (Settled)

### Which API removes the page from the tree?

- Hide the web view with the accessibility API. Marking it as not an element may pass its children up, so WebKit's web area may stay in the tree.
- Override `accessibilityChildren` on the web view, or on `BrowserView`, to return the card alone while it shows.
- Hide the web view itself. This changes what the pane draws, and a sighted user would no longer see the page under the scrim.

Checked 2026-12-15: the first candidate stalls like no change. The second and third both answer in about 0.16 s. The
third changes what the pane draws.

Chosen: override `accessibilityChildren` on `BrowserView`. While the page is out of the tree, the override leaves the
page's web view out of the children. It decides at call time, by the rule in "Which pages leave the tree?", so no
flag can go stale. The spike measured it at 0.165 s with the card and its OK button found, and the pane draws the same as before.

Marking the web view as not an element stalled like no change. Hiding the web view answered too. But it removes the
page a sighted user sees under the 70% scrim, and a hidden web view may report itself not visible to the page. An
override on `BrowserWebView` was not measured. It would need the web view to learn its tab's card state, which brings
back the stale-flag risk.

The children list is not the only path to the web view. `BrowserApplet.focus()` makes the web view first responder
whatever the page's process does. So a pane that takes the keyboard while its page is out of the tree puts focus in the
blocked page. Keys
then go to the page, and the app's focused element resolves into the web view. VoiceOver also walks navigation order,
which the spike did not check. Both are checks on M1, so the fix covers every path an assistive client uses.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### Does the debugger pause view count?

`BrowserTab.holdsDialog` already groups a debugger pause with a dialog, and the pause view covers the page the same way.

- Cover only the dialog card. Plain behavior.
- Cover the pause view too. The error page is not covered, since a page under it is not waiting.

Checked 2026-12-15: a debugger pause does not stall a query, per the pause-card UI test above. The pause view shows in
two modes. `.paused` covers a paused page, and `.stopped` covers a debugger that could not confirm a resume.
`holdsDialog` groups only `.paused` with a dialog.

Chosen: cover only the dialog card. A paused page still answers a snapshot, so no failure needs a change. The grouping
in `holdsDialog` serves the hang bound, where it means a silent page is not hung. It says nothing about accessibility.
Leaving a paused page out of the tree would take it from VoiceOver users to fix nothing. A VoiceOver user can still
reach page elements under the pause view that a sighted user cannot click. Nothing traced shows harm from that.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### Which pages leave the tree?

Asked as: is the rule "card showing" or "process blocked"?

- Derive it from what `BrowserView` shows. The page leaves the tree while the card shows, whatever the process does. A pop-up that shares its opener's process and waits on the opener's `alert()` shows no card, so it still stalls.
- Derive it from the process. This covers the pop-up. It needs a signal for a blocked process, which WebKit may not give.

Checked 2026-12-15: WebKit's public API gives no signal for a blocked process. The host does keep each pop-up's opener,
as a weak `opener` on `BrowserTab`, and `PageDialogs` can tell whether a tab holds a dialog. So the host could know that
a pop-up's opener waits, without WebKit. A pop-up adopts the configuration WebKit hands it for its opener. Only code
comments say the two share a content process. One says a pause of an opener stopped its pop-up's timers.

Probed 2026-12-15, on the local branch `agent/discovery/uterm-080-popup-probe`: a page opened a pop-up with a click,
and the pop-up opened selected. The background opener then called `alert()`, and the pop-up showed no card. Before the
alert, a query for the address bar answered in 0.076 s. After it, the next query never returned, and the test's 1
minute allowance ended it. So an opener's `alert()` does stall a snapshot while its pop-up is selected.

Probed 2026-12-15, on the same branch: pane 1's page waited in `confirm()` under its card, with the spike's children
filter leaving that page out. Pane 2 showed a page of the same site. The query answered in 0.116 s, with the card
found. So in the plain case a page of the same site in another pane does not share the blocked process. The doc comment
on `LiveContentViews` still says a content process can serve a tab in another pane. No probe has shown a case where it
does.

Chosen: a page leaves the tree while its content process also serves a page that waits in one of its own dialogs. A
page under its own card is one case of the rule, since the dialog's page shares its own process.

- An app-wide registry, like `LiveContentViews`, holds the live `PageDialogs` instances weakly. Which tabs wait is
  read from their pending entries at call time, so the registry mirrors no dialog state. It does not use
  `BrowserTab.holdsDialog`, which also counts a debugger pause.
- At call time, through a provider the applet installs on `BrowserView`, the applet compares its selected page's
  content process id with the ids of the waiting pages. `BrowserView` itself still holds no browsing state. The id
  comes from `PrivateWebKit.contentProcessIdentifier`, the read hang recovery already uses. No id is stored, so none can
  go stale.
- When an id is unknown, as on a macOS that does not report it, the page leaves the tree while any tab in its whole
  opener chain holds a dialog. The chain runs both ways and through every hop.
- When the rule takes out the selected page and no card shows, the override puts a placeholder in its place. It is a
  non-editing view that draws nothing and can take the keyboard. It names the tab whose dialog waits and says to
  select that tab. Keyboard focus never goes to the blocked web view.

The rule follows the process, which is what blocks. So a pop-up WebKit moved to another process stays in the tree, and
a tab in another pane that shares the blocked process leaves it. A rule on the card alone leaves the probed pop-up stall
in place. That fails the Summary, since the opener waits in its own dialog and the snapshot of the app never returns.
A rule on the opener alone misses a chain of more than one hop and a tab in another pane. It also takes out a pop-up
that no longer shares the process. Taking every browser page out while any dialog waits meets the goal too. But a
background tab's dialog waits until the user selects that tab, so VoiceOver would lose every page for that long.

Leaves undone: with no process id, a tab in another pane that shares the blocked process stays in the tree. So does a
pop-up whose intermediate opener closed, since `opener` is weak. A sighted user sees a page that does not respond, with
no visible note. A visible note would be a new UI element, and it is not part of this design.

**Decided by:** user, 2026-12-15

### Do capture and PDF output use the same rule?

A capture of a tab and a page's PDF output already refuse a page under its own dialog. They check
`dialogs.first(for: tab)` in `BrowserApplet+Capture.swift` and `BrowserApplet+PageOutput.swift`. Their doc comments say
`takeSnapshot` and `createPDF` do not complete while the page's process waits. A selected pop-up whose opener waits in
`alert()` passes that check. So the call is not refused at once, and it runs until the host's time bound. That is
traced in code, not probed.

Chosen: both use the rule in "Which pages leave the tree?". A capture or a PDF of a page whose content process serves a
waiting dialog is refused at once, with the same refusal a page under its own dialog gets. This is the same failure as
the stall: the host asks a blocked process and waits. One rule then serves accessibility, capture, and PDF output.

Leaves undone: nothing for these two calls. Other host calls that wait on the content process were not surveyed.

**Decided by:** user, 2026-12-15

### Do run end and the hang bound use the same rule?

A run end spares a scripted tab from its rebuild only when the tab has a dialog of its own. Otherwise it calls
`rebuild`, and the rebuild ends the tab's content process with SIGKILL first. The hang bound skips a replacement only
when `holdsDialog` is true for the tab itself. A pop-up shares its opener's content process, as the probe showed. So a
run end, or a hang bound on a reload of the pop-up, can kill the process under an opener that waits in its own dialog.
The opener's page dies, its dialog is dismissed, and input it held but had not sent is lost. The run-end path is traced
in code. The hang-bound path is not probed.

Chosen:

- A rebuild at run end, of a tab with no dialog of its own, drops the old view and ends its content process only when
  no other live view uses that process. That is the check `killUnused` already makes against `LiveContentViews`. A
  tab with its own dialog keeps waiting to be rebuilt, and its rebuild still ends its process, as today, even when
  another tab shares it. Otherwise the page, which a run scripted, would resume on the dismissed answer. A tab that
  shares the process recovers as it does from any lost process.
- The hang bound treats a tab whose content process serves a waiting dialog as waiting, not hung, by the rule in
  "Which pages leave the tree?". It does not replace the view, so it ends no process.

The kill on a rebuild exists so that a page waiting in its own dialog never resumes on the answer. A tab with no
dialog has no answer to resume on. Dropping its view ends its document without the kill, unless code in it is still
running, as "Leaves undone" says. Deferring the rebuild instead would not help: the rebuild would still end the
shared process after the opener's dialog is answered, so the opener's page would die right after the user answered it.

Leaves undone: when a scripted tab waits in its own dialog at run end, answering it still ends the process another tab
shares, as today. That tab reloads, and input it held is lost. A process that spins and is shared with another tab
is still ended by the hang bound, as today, since it serves no waiting dialog. A run pop-up that is busy, or waits
inside its opener's dialog, when the run ends keeps running its code in the spared opener's process. Only a kill would
stop it, and the kill would end the opener's page. The user accepted this limit. Amended 2026-12-20; see Decision Log.

**Decided by:** user, 2026-12-15

### How does a page that becomes blocked hear it?

The rule is read at call time, which answers queries. Nothing fires when a page becomes blocked or unblocked. So focus
already inside the selected pop-up stays in its web view when the opener calls `alert()`, since `syncDialog` finds no
dialog for the pop-up and returns. VoiceOver keeps a cached tree, so without a layout-changed notification it keeps the
stale page or the stale placeholder. A tab in another pane hears nothing from the other pane's dialog.

- Each dialog that starts or ends announces the change. Each browser pane checks its page against the rule, posts a
  layout-changed notification, and moves focus out of a page that is now blocked.
- No announcement. Focus inside a page that becomes blocked stays there, and VoiceOver may read a stale tree.

Chosen: each dialog that starts or ends announces the change, in both directions. The live `PageDialogs` lists make the
announcement themselves, from their four mutators: `hold`, `settle`, `dismissAll(for:)`, and `dismissAll()`. So no
`syncDialog` call site can miss it, and `close()`, which dismisses without `syncDialog`, is covered. Each browser pane
then checks its page against the rule. It posts a layout-changed notification that names the element now in the page's
place, so VoiceOver's cursor moves off blocked content. It moves focus out of a page that is now blocked. When the page
returns to the tree, a pane whose keyboard sat on the page's stand-in gives it back to the page. Amended 2026-12-20;
see Decision Log.

A page can also return to the tree with no dialog starting or ending, when a load moves it to another process. So any
change the selected tab reports, such as a load that finishes, runs the same check in its pane.

Announcing only within the dialog's own pane covers every traced case, since a pop-up always opens in its opener's
pane. But it leaves the settled rule's cross-pane case with focus in a page the rule takes out. No announcement leaves
focus in a page that becomes blocked, against the settled rule.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### Where does focus go when the selected page is out of the tree and no card shows?

Focus never goes to the blocked web view. The address bar is an editable field, so typing would land there and a
Return would submit it as an address.

- A non-editing responder, such as the placeholder or `BrowserView` itself.
- The address bar.
- The placeholder as a non-editing first responder, and the blocked web view refusing first responder at call time,
  through the same provider.

Chosen: keyboard focus goes to the placeholder, made a non-editing view that can take first responder. The blocked web
view refuses first responder at call time, through the provider the override uses, so no path can hand it the
keyboard. That covers a mouse click on the frozen page too: with no card, nothing covers the page, and a click would
otherwise make the web view first responder. VoiceOver reads the focused placeholder, which names the tab whose dialog
waits, and a test can find it. Focus on `BrowserView` itself would read only as a group. The address bar is editable,
and a stray Return would reload the page.

The user's 2026-12-15 gate answer made the placeholder focusable in "Which pages leave the tree?".

A program's input meets the same page as the user's does. A program's `click` or `scroll` goes to the page and leaves
the keyboard where it is, as the user's click and wheel do. WebKit holds either while the process waits and delivers it
when the dialog ends, a click with user activation. A program's key press or typed text is refused and sends nothing,
since the user's keys land on the placeholder and reach no page. A refusal names the waiting tab only to a caller that
may read it: the user, or a program when the tab is in the same pane. Otherwise it says the tab is in another pane.
Amended 2026-12-20; see Decision Log.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### What happens to a blocked page in fullscreen?

A page in fullscreen sits in WebKit's own fullscreen window, outside `BrowserView`. Per UTERM-078's probe, nothing
leaves fullscreen while the page's process is busy except ending the process.

- An accessibility override on `BrowserWebView` that asks the same call-time provider. The web view keeps its class in
  WebKit's fullscreen window. Whether an override on the web view itself keeps WebKit's web area out of the tree is not
  probed. The spike measured only the parent's override.
- End the content process at once. The pop-up leaves fullscreen, and the opener's page dies under its dialog.
- Accept the risk. A snapshot stalls while a fullscreen pop-up's opener waits in a dialog. The opener's card can be
  answered only from the pane, and the busy pop-up cannot leave fullscreen. So the user's only way out is UTERM-078's
  Esc panel and its Replace Page choice, which ends the process and the opener's page with it.
- Leave fullscreen as WebKit does for a page's own dialog. When a dialog starts in a process that also serves another
  tab's fullscreen page, uniterm sends `cancelOperation` to that page's window. The page returns to the pane, where the
  override covers it and the user can reach the card.
- Dismiss the other tab's dialog. While a page in the dialog's process is fullscreen, the other tab's dialog is
  answered as dismissed at once, and the pane posts a notice that names the tab and says its dialog was dismissed.
  Nothing stalls and nothing dies, but the page's question gets the cancel answer without the user seeing it.

Chosen, conditional on a probe: leave fullscreen with `cancelOperation` when the dialog starts. If the probe shows the
exit waits on the blocked process, dismiss the other tab's dialog instead. M4 runs the probe first.

UTERM-078's finding that nothing leaves fullscreen while the process is busy came from a page that spun, not one that
waits on a dialog reply. Whether `cancelOperation` exits while the process waits on another page's `alert()` is not
known. Leaving fullscreen keeps the dialog and the page. It reuses what WebKit does for a page's own dialog, and adds
no rule. An accessibility override on `BrowserWebView` alone would fix the snapshot at best. A sighted user would stay
stuck, since Esc waits on the process and the card sits in the pane behind WebKit's window. Their only exit would be
UTERM-078's Replace Page, which ends the opener's page. Ending the process at once loses the opener's dialog and input,
against M3. Accepting the risk leaves the stall and the same kill-only exit.

The probe needs a standalone `WKWebView` with element fullscreen on, as UTERM-078's probes used. It was not run in this
review. Nothing here can be built before UTERM-078 M2 lets pages enter fullscreen, so M4 depends on it.

Leaves undone: until the probe runs, which of the two mechanisms ships is open. The fallback answers the opener's
question with Cancel without showing it.

**Decided by:** user, 2026-12-15
**Pending override:** when the opener's run ended while its dialog waited, rebuild the opener instead of dismissing
its dialog. M3's rule for a tab with its own dialog after a run, which the user kept on 2026-12-15, ends that tab's
process on the rebuild, so the fullscreen page that shares it ends too, against this decision's "nothing dies". The
notice then says the tab was rebuilt and the fullscreen page ended. Recommended by work-queue.
**Pending override:** dismiss the other tab's dialog only while the page's fullscreen window is on screen. A pop-up
that still reads as fullscreen after a tab switch took that window away leaves the dialog for the user, since its card
is reachable then and nothing covers the screen. This narrows "While a page in the dialog's process is fullscreen".
Recommended by work-queue.

## Design Decisions (Open)

None.

## Risks

- **The cause is wrong** — likelihood: low, impact: high. Hiding the page would then remove it from VoiceOver while the stall stays. Mitigation: the 2026-12-15 spike confirmed the cause. Leaving the web view out of the tree made the query answer.
- **A flag set in `syncDialog` goes stale** — likelihood: medium, impact: medium. `syncDialog` has 10 call sites, `BrowserApplet.close()` hides the card without it, and the selected web view is swapped in through `show(page:)`. Mitigation: the override decides at call time, from the page it holds and the registry of waiting views, so no flag is stored.

- **A blocked page in fullscreen** — likelihood: medium once UTERM-078 lands, impact: high. A pop-up in fullscreen sits
  in WebKit's own fullscreen window, outside `BrowserView`. Per UTERM-078's probe, only a page's own dialog ends
  fullscreen. So a fullscreen pop-up whose opener waits in `alert()` would stall a snapshot that the override cannot
  reach. UTERM-078's probe found that no request leaves fullscreen while the page's process is busy, and only ending the
  process did. Mitigation: M4 leaves fullscreen when the dialog starts, or dismisses the other tab's dialog if the
  probe shows the exit waits. See "What happens to a blocked page in fullscreen?".
- **WebKit runs a frame in its own process** — likelihood: low, impact: medium. With site isolation, a cross-site
  frame's dialog would wait in a process whose id differs from the main frame's id, so the comparison would miss it.
  Mitigation: an M1 check puts the dialog in a cross-site frame, so the tests fail if WebKit turns this on.
- **The id read runs on every accessibility call** — likelihood: low, impact: low. The read checks the selector's
  name and encoding each time, and VoiceOver queries often. Accepted: the read has no side effect and does not touch
  the content process, so its cost is bounded.

## Milestones

### M1: The card answers while the page waits

**Status:** DONE

- A UI test waits for the card and then queries `browser-dialog-controller` while the page waits in `confirm()`. It hangs today.
- A UI test selects a pop-up whose background opener waits in `alert()`. A query for the address bar and for the
  placeholder answers. It hangs today.
- With the card showing, focusing the pane puts the keyboard on the card, not the page. With the page out of the tree
  and no card, focusing the pane never puts the keyboard in the page. In both, a query that reads the focused element
  answers while the page waits.
- Every path that gives the keyboard to the page honors the rule: `focus()`, Escape in the address bar, a typed load,
  a new tab, lost content, a pop-up's insertion, a controller's input, and a click on the page area.
- The pop-up is selected with the keyboard in it when its opener calls `alert()`. Focus leaves the page, and a query
  that reads the focused element answers. After the opener's dialog is settled by any path, including a controller and
  a closed pane, focus that sat on the stand-in returns to the page.
- VoiceOver's cursor resting on the pop-up's content when its opener calls `alert()` moves to the placeholder.
- For a page's own dialog, focus and the layout-changed notification end on the card, not on the placeholder, though
  the announcement runs before `syncDialog` shows the card.
- When focus returns to the page, the rule already reads the page as not blocked, and only one of the announcement and
  `syncDialog` moves focus.
- A test builds a tab in another pane that shares a blocked process, or records that the cross-pane announcement is
  pinned by the fix, not by a reproduced bug.
- A load that moves a page to a new process while its opener waits returns the page to the tree and gives its focus
  back.
- The focusable stand-in draws nothing on screen, no focus ring included.
- The placeholder takes the keyboard only while its page is out of the tree with no card. A click on a gap in the
  chrome while the page is in the tree leaves focus where it was.
- The indexed children calls and the hit test leave out the web view while the page is out of the tree. A hit test
  over the page area returns the card or the placeholder.
- VoiceOver's cursor resting on page content when the dialog opens does not stall VoiceOver.
- With the content process id unreadable, a pop-up whose opener waits leaves the tree through the opener chain.
- A paused page stays in the tree. A query for a page element answers while the page is paused in the debugger.
- A pop-up opened by a cross-site frame is selected while that frame waits in `alert()`. A query answers. The check
  fails if WebKit puts the frame in its own process.
- An accessibility probe, or a VoiceOver hand check, shows that navigation order also leaves out the web view while
  the page is out of the tree.
- After the opener's dialog is answered, the pop-up's page is back in the tree without the tab being reselected.
- For each wait the host answers, a probe shows whether a snapshot stalls while it waits: `alert()`, `confirm()`,
  `prompt()`, and the open-app question held in `decidePolicyFor`. Each wait that stalls takes its page out by the rule.

**As built:**

- The two regression tests were written first and run on the unfixed code in the `uniterm-ui` VM. Both hung past their
  time allowance: the controller-note query over a page waiting in `confirm()`, and the address bar and note queries in a
  selected pop-up whose background opener waits in `alert()`. The reproductions were rebuilt from the steps under
  "Facts checked on 2026-12-15", since the spike branches are not in this clone.
- Probe of each wait the host answers, on the unfixed code in the same VM: a page waiting in its own `alert()`,
  `confirm()`, or `prompt()` stalled every query until the allowance ended. A query of the page answered while the
  question about opening another app held WebKit's policy decision, so that wait leaves the page in the tree and the rule
  does not count it. A query of a page's text answered while the page was paused in the debugger.
- The rule's registry holds the live dialog lists weakly, and every list announces from its four mutators, after any
  answer reaches the page. A change to the selected tab also runs the check, for a load that moves the page to another
  process. See the Decision Log entry of 2026-12-20.
- Every list of children an assistive client can ask the pane for goes through one filter: children, navigation order,
  and the indexed reads. The hit test over the page area finds the card's element or the note. AppKit's visible
  children read empty for the pane in a package test, so they have no override.
- The note is a static-text element named `browser-page-waits`, which says "This page waits on a dialog in the tab
  “…”. Select that tab to answer it." It draws nothing and has no focus ring, takes no click, and takes the keyboard only
  while the page is out with no card. A key typed on it reaches nothing.
- A refused web view leaves AppKit's first responder on the window, not on the note. So every focus path in the applet
  asks the pane for the stand-in instead of naming the web view, and the refusal is the backstop for a path the applet
  does not own. A card that hides over a page that answers hands the keyboard to the page first, so it moves once.
- What WebKit does with a click on a page whose process waits, probed in the VM: the user's click on a waiting
  pop-up left the keyboard on the note, and WebKit held it and delivered it once the opener's alert ended, with user
  activation at the press. A program's click on the same kind of page arrived after the answer too, with
  activation at the press.
- A program's scroll on a waiting page reached the page after the answer in one run and not in the next. Traced in the
  VM: the scroll reached the web view every time, and the page lost it in 5 of 6 tries on a waiting page and in 3 of 3
  on a page that answered. The test scrolled a pop-up that had not yet committed its first frame, and WebKit drops a
  wheel then, waiting or not. With the test waiting for two rendering updates first, the page got the wheel in 12 of 12
  tries, waiting or not. The user's wheel on a waiting pop-up, after a click on it, arrived after the answer in 9 of 9
  tries across two UI runs. The tests assert both.
- Not explained: in the VM, the user's wheel on a freshly opened pop-up was lost in 6 of 6 tries before any click
  reached the pop-up, whether the page waited or not. In the run that watched for it, the page saw no pointer move either. Every wheel after a
  click arrived. It does not depend on the dialog, so M1 records it and goes on. So a program's click and scroll go to the page without moving the keyboard, and
  its key press and typed text are refused. See the Decision Log entries of 2026-12-20. The user's wheel was not probed.
  It goes into WebKit by the same view call as the program's.
- A package test cannot send the user's click: a click through the harness's window, which is never on screen, did not
  reach even a page that answers. The user's side is the UI test's to show.
- A refusal names the waiting tab only to a caller that may read it, through one helper that M2's refusals will reuse.
  A program hears a tab of another pane only as being in another pane. A title is cut as a read's reply cuts it.
- The cross-pane case and a load that moves a page to another process are pinned with made-up process ids in package
  tests. WebKit made no shared process across panes in the 2026-12-15 probe, so the cross-pane announcement is pinned by
  the fix, not by a reproduced bug.
- A cross-site frame's pop-up opened by a `target=_blank` link ran in a process of its own on the VM, since WebKit
  implies `noopener` there, and a query answered with no change. The UI check opens the pop-up with `window.open` from
  the frame's click instead, which keeps it in the frame's group.
- Found on the way, fixed in its own hunk: a reopened tab showed another tab's dialog card, as a new tab did before
  "Show the right dialog card when a new tab opens". It now checks the card as a new tab does.
- Left to the user: VoiceOver's cursor resting on page content when the page's own dialog opens, and on a pop-up's
  content when its opener calls `alert()`. The package tests show the layout change names the card or the note, and the
  UI tests show queries answer. Neither proves what VoiceOver does with them.
- Every run was in the `uniterm-ui` VM, whose macOS build this milestone did not read again. UTERM-078 M1 recorded it as
  macOS 26.6.2 (25G83). None of it covers the user's Mac.

### M2: Capture and PDF refuse a page whose process waits

**Status:** DONE

- A capture of a selected pop-up whose opener waits in `alert()` fails at once with `pageBlocked`. Today it runs to
  the host's time bound.
- A PDF of the same page fails at once, with the same error code a page under its own dialog gets.
- Each refusal's message names the tab whose dialog waits and says to answer it there. It names the tab only to a
  caller that may read it, and otherwise says the tab is in another pane. It does not send the caller to a dialog on
  the page itself. Amended 2026-12-20; see Decision Log.
- A capture and a PDF of a page whose opener is not waiting still succeed.

**As built:**

- The two package tests were written first and run on the unfixed code in the `uniterm-ui` VM, and both failed for the
  bug: a capture of a pop-up whose opener waited in a real `alert()` did not answer before the call returned, and a PDF
  and a find were taken with a handle. The AppletKit and WindowKit tests use the failure's new field for the name, so
  they could not run on the unfixed code.
- A capture, a PDF, and a find read the same rule and the same naming helper as M1's input refusal, so a refusal names
  the waiting tab only to the user, or to a program when the tab is in the same pane.
- The capture failure carries what keeps the page from answering, and every caller shows its words as they are: the
  user's screenshot line, a program's error and its notice to the user, a Janet capture error, and the driver's
  capture reply. A page under its own dialog keeps the words it had. The reason `page-blocked`, its code `failed`, and
  the reason tables did not change.
- Find shares the PDF's check, so it is refused the same way. See the Decision Log entry of 2026-12-20.
- The failure carries two versions of what keeps the page from answering, decided at once: what the caller may be
  told, and what the user may be told. A program's error and the driver's reply carry the first, so a tab in another
  pane reads there only as being in another pane. The notice the user reads of a program's failure carries the second,
  and names the tab.
- The cross-pane case, and a page that captures again once that other tab runs in a process of its own, are pinned
  with made-up process ids, as in M1. The pop-up case runs a real alert in a real opener.
- Every run was in the `uniterm-ui` VM. None of it covers the user's Mac.

### M3: Run end and the hang bound spare a process that serves a waiting dialog

**Status:** DONE

- A run ends while its pop-up is scripted and its opener waits in `alert()`. The pop-up is rebuilt, and the opener's
  page and dialog survive, both before and after the dialog is answered. Today the shared process is killed.
- A run ends while the opener and its pop-up are both scripted, and the opener waits in its dialog. The pop-up's
  rebuild leaves the process alone while the opener uses it. Answering the opener ends the process, so the opener's
  page never resumes, and neither tab stays marked as ended on a view that already recovered.
- A rebuilt tab whose process no other view uses still has that process ended, at run end and after its own dialog is
  answered. The tab's own view does not count as another user of its process.
- A pop-up rebuilt while its opener waits loads in a new process, or loads once the dialog is answered. The hang bound
  does not replace it meanwhile, including while its new view has no process id yet.
- A timer the run set in a pop-up that is rebuilt while its opener waits never runs once the opener's dialog is
  answered. The test has the timer mark the opener's title, and the mark never appears.
- A reload of a pop-up whose opener waits in `alert()` runs out the hang bound without the shared process being
  killed.

**As built:**

- Every test that rests on a shared process opens the pop-up with `window.open` from a real opener, reads both
  content process ids through WebKit, and fails before it acts when they differ. A kill reaches only a process the test
  recorded.
- The tests were written first and run on the unfixed code, from a clone, in the `uniterm-ui` VM. Seven failed for
  the bug: the opener waiting in `alert()`, both tabs scripted, the spared pop-up's mark, the dropped pop-up's timer,
  both hang-bound cases on a rebuilt pop-up, and the reload of a pop-up. In each, the run end or the bound killed the
  shared process or replaced the pop-up, or the spared pop-up kept its mark. The timer test failed on the kill, which
  ended the opener's page, so only the fixed tree shows the timer's order. Three tests pass on both trees, since they
  pin what the rebuild must keep: a process only one rebuilt tab uses ends, a tab alone on its process ends it after its own dialog,
  and two rebuilt tabs on one process signal it once. A unit test of the check that leaves the rebuilt tab's own view
  out could not compile on the old code.
- The rebuild decides on the kill before it replaces the view, not after, so a process nobody else uses ends ahead of
  the fullscreen handoff as before. See the Decision Log entry of 2026-12-20 on the order.
- A tab that loses its process no longer counts as spared or as waiting to be rebuilt. That is what keeps a spared
  pop-up from staying marked after its opener's answer ends their process. See the Decision Log entry of 2026-12-20.
- A rebuild's own load restores the page's history and arms no hang bound. So the bound on a rebuilt pop-up arms only
  when the user reloads or navigates it, and the tests reload it. In the VM the rebuilt pop-up's new view had no
  process id at the rebuild and loaded in a new process.
- A timer the run set in the pop-up did not run after the opener's answer: the dropped view was released, both
  timers fell due while the alert held the process, and the opener's own control timer ran after the answer while the
  mark never appeared. Two runs in the VM show this. It is WebKit's order of a page close and a due timer, which no
  test can force.
- The hang bound's case with no process id is pinned with made-up ids, as in M1. The real test fires its bound while
  the new view has no id yet too, but that gap rests on when WebKit launches the process.
- Two probes tested the decision's premise that dropping a view ends its document without the kill. They ran in the
  `uniterm-ui` VM on macOS 26.6.2 (25G83), once each on the fixed and the unfixed tree. Each used a spared opener with
  typed input and the run's pop-up on the opener's process. They assert nothing the product guarantees, so they were
  not kept as tests.
  - A pop-up spinning in `while (true) {}` when the run ended: on the fixed tree, no signal went out. The process
    still ran, and the opener did not answer `1 + 1` within 5 seconds. Its page stayed frozen in place. The dropped
    view was released on the app's side. On the unfixed tree, the run end killed the process, and the opener lost its
    page.
  - A pop-up looping on synchronous requests to the fixture server: on the fixed tree, the requests went on after the
    run ended, 16,297 at the run end, 18,348 two seconds later, and 20,305 four seconds later. The opener did not answer
    within 5 seconds. On the unfixed tree, the count stopped at 16,418 at the run end and stayed there.
  - The pop-up called `opener.confirm('x')` and then `fetch('/after')`, and the pane held the dialog as the
    opener's. The run end spared the opener and dropped the pop-up with no signal. When the user answered, `/after`
    reached the server once. On the unfixed tree, the run end killed the process, and `/after` never arrived.
- No docs changed. The scripting reference says a run's end rebuilds a scripted tab, and says nothing of its process.
- Every run was in the `uniterm-ui` VM, on macOS 26.6.2 (25G83). None of it covers the user's Mac.
- Known limit: a run pop-up that is busy, or waits inside its opener's dialog, when the run ends keeps running its code in the spared opener's process. Only a kill would stop it, and the kill would end the opener's page. It needs a program that hangs or misbehaves on purpose.

### M4: A blocked page in fullscreen returns to its pane

**Status:** DONE

Depends on UTERM-078 M2, which lets pages enter fullscreen.

- A standalone `WKWebView` probe, with element fullscreen on, shows whether `cancelOperation` takes a fullscreen pop-up
  out of fullscreen while its opener waits in `alert()`. The result and the mechanism it picks are recorded in the As
  built block.
- A pop-up in fullscreen whose opener calls `alert()` leaves fullscreen, or the opener's dialog is dismissed with a
  notice that names the tab, by the probe's result. A query answers either way.
- The dismissal's notice uses a named pane surface, and VoiceOver announces it.
- M4 sends no `cancelOperation`, since the probe found that the exit waits on every build. An exit the user's Esc asks
  for falls under UTERM-078's 10 s bound, and a page that waits on another tab's dialog never reaches its Replace Page
  panel, which would end the opener's page. Amended 2026-12-20; see Decision Log.

**As built:**

- The probe ran first, as a standalone AppKit program built with `swiftc` in each VM and deleted afterwards. It is in
  no commit. Three runs per case on each of `uniterm-ui` (macOS 26.6.2, 25G83), `uniterm-ui-267` (26.7.4, 25G429), and
  `uniterm-ui-27` (27.3, 26C62), all with Xcode 26.6 (17F113).
- Method: a host window holds an opener `WKWebView` with element fullscreen on. `window.open` makes a pop-up from the
  configuration WebKit hands over. The opener's view leaves the window, as a background tab's does, and the pop-up's
  takes its place. Every run read the same content process id for both views. The pop-up entered fullscreen through the
  public `evaluateJavaScript`, and the opener then called `alert()`, whose completion was held until 12 s. In every
  run an `evaluateJavaScript("1")` on the pop-up did not answer within 1 s while the alert waited. Readings at 0.1,
  0.7, 2, 5, and 10 s, and at 12.1, 13, and 15 s after the answer. Cases: A sends nothing; B sends `cancelOperation`
  to the pop-up's window when the alert arrives; C sends it 0.5 s later; D asks for fullscreen and raises the alert at
  once, and sends it to whichever window holds the pop-up then.
- macOS 26.6.2 (25G83):

  | Case | Through 10 s | After the answer |
  |---|---|---|
  | A | 3 of 3 in fullscreen, WebKit's window on screen | still in fullscreen at 15 s |
  | B | 3 of 3 in fullscreen, WebKit's window on screen | out by 13 s, back in the host window |
  | C | 3 of 3 in fullscreen, WebKit's window on screen | out by 13 s, back in the host window |
  | D | 3 of 3 still entering, WebKit's window not shown; the cancel reached the host window | entered by 13 s |

- macOS 26.7.4 (25G429):

  | Case | Through 10 s | After the answer |
  |---|---|---|
  | A | 3 of 3 in fullscreen, WebKit's window on screen | still in fullscreen at 15 s |
  | B | 3 of 3 in fullscreen, WebKit's window on screen | out by 13 s, back in the host window |
  | C | 3 of 3 in fullscreen, WebKit's window on screen | out by 13 s, back in the host window |
  | D | 3 of 3 still entering, WebKit's window not shown; the cancel reached the host window | entered by 13 s |

- macOS 27.3 (26C62):

  | Case | Through 10 s | After the answer |
  |---|---|---|
  | A | 3 of 3 in fullscreen, WebKit's window on screen | still in fullscreen at 15 s |
  | B | 3 of 3 in fullscreen, WebKit's window on screen | out by 13 s, back in the host window |
  | C | 3 of 3 in fullscreen, WebKit's window on screen | out by 13 s, back in the host window |
  | D | 3 of 3 still entering, WebKit's window not shown; 2 cancels reached WebKit's window, 1 the host window | 2 out by 15 s, 1 entered |

- So on every build `cancelOperation` waits for the alert and takes effect only after the answer. M4 builds the
  fallback the decision names: a dialog that starts while a page of its process holds the screen in another tab is
  dismissed, and the pane's banner names the tab. No build exited, so no build gets `cancelOperation`, and nothing
  switches on the macOS version. See the Decision Log entry of 2026-12-20 on the probe.
- The 10 s bound never offers to replace a page that waits on another tab's dialog. While WebKit's window is gone it
  waits again, as for the page's own dialog. While the window is up it dismisses the other tab's dialog and waits
  again. Before this change the bound offered Replace Page in both, which a package test on the unfixed code showed.
  The lookahead found the window-gone case on macOS 26 after a tab switch to the opener. A page a closed tab left in
  WebKit's window follows the same rule, by its process id. See the Decision Log entries of 2026-12-20.
- The banner is the pane's load-failure strip with a new cause, labelled "Dialog dismissed" for accessibility, with
  no Choose Another button. An opener due a rebuild after a run gets its own cause, labelled "Tab rebuilt", whose text
  says the tab was rebuilt and the fullscreen page ended. See the pending overrides on "What happens to a blocked page
  in fullscreen?". The status bar keeps the same warning as the record. Both name the tab to the user only.
- The announcement is posted on the app, not on the strip. The strip's window can sit on another Space while the page
  holds the screen, and a query for the strip found nothing then. A package test checks the post's element is the app.
  Whether VoiceOver hears it is not shown by any test. That check stays with the user.
- A dialog that waits while no page of its process holds the screen is left for the user: a pop-up whose WebKit window
  is gone, and a page in fullscreen that runs in another process.
- `docs/scripting.md` says that uniterm dismisses such a dialog, and that the panel never offers to replace such a
  page.
- Every test was written first and run on the unfixed code in the `uniterm-ui` VM. Both bound tests on a real pop-up
  failed there because the panel offered Replace Page. Three dismissal tests failed because the opener's dialog was
  never dismissed: a real alert, a page in another pane, and a page a closed tab left in WebKit's window. A test that a
  dialog nothing covers is left waiting passes on both trees, since it pins the rule. The new UI test failed at the wait
  for the opener's script, with the pop-up still in fullscreen. The unit tests of the bound and of the banner could not
  compile on the old code.
- The UI test reads the banner's text through the debug hook while the pop-up holds the screen, and its accessibility
  name and value once the pop-up leaves on Esc. In its first run a query for the banner's label while the pop-up held
  the screen found nothing. Why is not known: the main window may be on another Space then, or the label may not be
  exposed under the strip. The query after the exit passes.
- The case the lookahead found after a tab switch on macOS 26 is pinned by a package test with WebKit's window gone.
  No UI test drives it, since the debug hook cannot select a tab under a fullscreen page.
- After the review's fix round, the package suites for the browser, the window, and the applet kit passed in
  `uniterm-ui`: 2977 tests, 22 skipped. So did the three browser UI classes there: 53 tests. The new rebuild-branch
  test was written after the code it covers, so it pins the notice and did not fail first.
- All three VMs ran the new UI test and passed. On `uniterm-ui-27` the run's list of reached processes named pid 1398
  with no bundle ID, which the same log names as uniterm itself.

## Decision Log

- 2026-12-10: Drafted from the bug file after a triage run. The user chose to open a proposal over fixing it now.
- 2026-12-15 (discovery run): A UI spike confirmed the cause and timed each candidate. The results are under "Facts
  checked on 2026-12-15". M1 was "Confirm the cause", a design spike, which is not a milestone. The spike did that
  work, so M1 now carries the fix's regression test only. Its check "The result says whether the web view's absence
  from the tree is enough" is answered and removed. Correction of fact: the risk said "`syncDialog` has 11 callers";
  it has 10 call sites. No decision was made.
- 2026-12-15: Review start: 1 milestone, 0 settled decisions, 2 risks, no `**Live after:**` lines or row gates, no
  out-of-scope statements; at the commit "Record what discovery found for the six draft proposals". The user asked for
  an autonomous review of the three open questions.
- 2026-12-15 (autonomous): The page leaves the accessibility tree through an `accessibilityChildren` override on
  `BrowserView`, decided at call time from what the view shows.
- 2026-12-15 (autonomous): Only the dialog card takes the page out of the tree. The debugger pause view does not,
  since a paused page still answers a snapshot.
- 2026-12-15 (autonomous): Routed two checks to M1: focusing the pane puts the keyboard on the card while it shows, and
  navigation order leaves out the web view too.
- 2026-12-15 (autonomous): A probe showed a selected pop-up stalls a snapshot while its background opener waits in
  `alert()`. A page leaves the tree while its content process serves a page that waits in a dialog, by process id at
  call time, with the whole opener chain when the id is unknown. A page taken out with no card gets an accessibility
  placeholder. Converged in 2 passes.
- 2026-12-15 (autonomous): No addition for a visible note on a page that waits on another tab's dialog.
- 2026-12-15 (autonomous, addition): Capture and PDF output refuse a page by the same rule, since a pop-up whose opener
  waits passes their own-dialog check and runs to the host's time bound. Brings in M2.
- 2026-12-15 (autonomous): Routed four checks to M1: the pop-up regression test, focus with no card, the page's return
  after the dialog ends, and the list of delegate calls that hold the process.
- 2026-12-15 (autonomous): Coherence review. The registry holds the live `PageDialogs` instances and reads them at
  call time, and the applet answers through a provider on `BrowserView`. The placeholder no longer moves focus to the
  address bar. Both are corrections to this review's own wording.
- 2026-12-15 (autonomous, addition): Run end and the hang bound use the same rule, since both can kill a process that
  an opener shares while it waits in its own dialog. Brings in M3.
- 2026-12-15 (autonomous): Routed to M1: every keyboard path, indexed children and hit test, VoiceOver's resting
  cursor, the unreadable-id fallback, a paused page staying in the tree, and a stall probe for each host-answered wait.
  Routed to M2: each refusal names the waiting tab.
- 2026-12-15 (autonomous): Growth check fired on the rule in "Which pages leave the tree?". Its passes added the
  registry, the id fallback, and the placeholder. This pass found three more cases: an announcement when a page becomes
  blocked, so focus inside it moves and VoiceOver hears the change; a non-editing focus target; and a fullscreen exit.
  They are held for the review gate, not added.
- 2026-12-15 (autonomous): Risks added: a blocked page in fullscreen, left unmitigated for the gate; a frame in its own
  process; the id read's cost, accepted.
- 2026-12-15 (autonomous): A probe found that a page of the same site in another pane did not share the blocked
  process.
- 2026-12-15 (autonomous, addition): Amended "Do run end and the hang bound use the same rule?". It said a tab whose
  process serves a waiting dialog "is not rebuilt at run end, and waits to be rebuilt as a tab with its own dialog
  does". The re-check showed the deferred rebuild still kills the shared process once the opener's dialog is answered.
  Now a rebuild ends the old process only when no other live view uses it, and the hang bound treats a process that
  serves a waiting dialog as waiting. This also spares a shared process when the other tab holds no dialog, such as
  unsent input.
- 2026-12-15 (autonomous): The held cases are listed as open questions for the gate. The fullscreen case now lists an
  override on `BrowserWebView`, ending the process, or accepting the risk, since UTERM-078's probe shows no exit
  works while the process is busy. Routed to M1: a cross-site frame's dialog. Routed to M3: both tabs scripted.

- 2026-12-15 (autonomous): Amended "Do run end and the hang bound use the same rule?" again. It said a tab with its own
  dialog "keeps waiting to be rebuilt, as today. Its rebuild ends the process the same way, so it never kills a process
  another live tab uses." The final re-check showed that a spared process lets the scripted page resume on the
  dismissed answer. That tab's rebuild now ends its process as today. Routed to M3: the tab's own view does not count
  as another user, and a rebuilt pop-up is not replaced while its opener waits. The cross-site check now selects a
  pop-up the frame opened.

- 2026-12-15 (autonomous): The closing re-check converged. The run-end Leaves undone line now covers either tab waiting
  in its own dialog. Routed to M3: a dropped pop-up's timer never runs, and the hang bound holds before the new view
  has a process id.
- 2026-12-15: Review gate: kept all. The user kept the process rule in "Which pages leave the tree?" with its cases, so
  the three held questions are settled next. The user kept capture and PDF output under the rule (M2), the run-end and
  hang-bound fix (M3), and a scripted tab's rebuild still ending a shared process after its own dialog.
- 2026-12-15 (autonomous): Each dialog that starts or ends announces it from the `PageDialogs` mutators. Each pane
  then posts a layout-changed notification, and moves focus out of a blocked page and back when it returns.
- 2026-12-15 (autonomous, override pending): Focus goes to the placeholder as a non-editing view, and the blocked web
  view refuses first responder. This changes the user's text "an accessibility element only", so it is a pending
  override on "Which pages leave the tree?".
- 2026-12-15 (autonomous, addition): A fullscreen page whose process serves another tab's dialog leaves fullscreen
  when the dialog starts. If a probe shows the exit waits, the other tab's dialog is dismissed with a notice instead.
  Conditional on the probe, which M4 runs first. Brings in M4, which depends on UTERM-078 M2.
- 2026-12-15 (autonomous): Routed to M1: a click on the page area, focus leaving a page that becomes blocked and
  returning after any settle, and VoiceOver's resting cursor in the pop-up case.
- 2026-12-15 (autonomous): Re-check fixes. The focus decision now says where focus goes while the pending override is
  open, or if the user keeps "an accessibility element only": to `BrowserView` itself. The fullscreen fallback no
  longer claims the held-limit dismissal posts a notice today, since it does not. Its notice is new. Impacts names
  UTERM-078's fullscreen bound. Routed seven checks to M1 and one to M4.
- 2026-12-15 (autonomous): The closing re-check converged. Routed to M1: `BrowserView` takes the keyboard only while
  its page is out, and focus returns from either stand-in. Routed to M4: the notice's surface, announced to VoiceOver.
- 2026-12-15: Review gate: one decision changed, one kept. Pending override answered by the user: in "Which pages leave
  the tree?" the placeholder was "an accessibility element only", and the user chose a focusable, non-editing
  placeholder. The focus decision's fallback to `BrowserView` is withdrawn. The user kept M4: a blocked fullscreen page
  leaves fullscreen, or the other tab's dialog is dismissed with a notice, by a probe run first.
- 2026-12-15: The user accepted the proposal. No decision earns an ADR: ADR-07 already states the principle, and each
  rule here stays inside the browser applet.
- 2026-12-17: Scheduled as UTERM-080 M1-M4 in queue.md.
- 2026-12-20 (work-queue, best guess): In M1, amended "How does a page that becomes blocked hear it?". It said each pane checks its page when a
  dialog starts or ends, and nothing else fired. A load can move a page to another process with no dialog starting or
  ending, which takes it out of reach of the waiting dialog, and M1 asks for its focus back. So any change the selected
  tab reports also runs the check.
- 2026-12-20 (work-queue, best guess): In M1, amended "Where does focus go when the selected page is out of the tree and
  no card shows?". It said no path could hand the blocked web view the keyboard, and said nothing of a program's input,
  which M1 first refused whole. A probe in the VM showed WebKit holds the user's click on a waiting page and delivers
  it with activation after the dialog ends, and a program's click arrives the same way. The user's wheel and a program's
  scroll were held and delivered after the answer too, once the page had committed its first frame. ADR-15 asks for one
  behavior whoever acts, so a program's click and scroll now go to the page without moving the keyboard, and only its
  keys are refused.
- 2026-12-20 (work-queue, best guess): In M1, a refusal names the waiting tab only to the user, or to a program when
  the tab is in the same pane, which it can list. A tab in another pane may be one the user opened, which ADR-14 keeps
  from a program, so the program hears only that the tab is in another pane. M2's check said each refusal names the
  tab whose dialog waits. It now names it only to a caller that may read it, since M2 reuses the same rule.
- 2026-12-20 (work-queue, best guess): In M2, find is refused by the same rule as a PDF. Find shares the PDF's check
  before WebKit is asked, and it waits on the same process, so a find on a pop-up whose opener waits would otherwise run
  until the dialog ends. Neither the decision "Do capture and PDF output use the same rule?" nor M2 names find, and
  neither is changed.
- 2026-12-20 (work-queue, best guess): In M3, the rebuild reads its view's process and decides on the kill before it
  replaces the view. The plan read the process first, then replaced the view, then asked whether any live view used
  it. Replacing the view starts the fullscreen handoff, which reads the page's fullscreen state and may close WebKit's
  window while the page is still entering. Today's rebuild kills before that, and the fullscreen UI tests pass in that
  order. Deciding first keeps that order for a process nobody else uses. A shared process is not killed either way. The
  check leaves the rebuilt tab's own view out by name, since that view is still registered as live.
- 2026-12-20 (work-queue, best guess): In M3, a tab that loses its content process leaves both the spared list and
  the list of tabs waiting to be rebuilt, whatever ended the process. A lost process ends every document the run
  touched, as a rebuild does. Without this, a spared pop-up stays marked after its opener's answer ends their shared
  process, against the check that neither tab stays marked on a view that already recovered.
- 2026-12-20 (work-queue, best guess): In M4, the probe found that `cancelOperation` waits for the opener's alert on
  macOS 26.6.2, 26.7.4, and 27.3, so M4 builds the fallback of "What happens to a blocked page in fullscreen?" alone and
  sends no `cancelOperation`. The run's plan said to send it on every build only if the builds differed. M4's fourth
  check said "The `cancelOperation` M4 sends falls under UTERM-078's 10 s bound, and an exit that waits never reaches
  its Replace Page panel". No send is left for it to bound, so the check now names the exit the user's Esc asks for.
  The decision itself is unchanged.
- 2026-12-20 (work-queue, best guess): In M4, the 10 s bound never asks about a page whose process serves another tab's
  dialog. While WebKit's window is gone it waits again, as for the page's own dialog, since the user can reach the card
  and nothing covers the screen. While the window is up it dismisses that dialog with the same notice, which frees the
  exit, and waits again. This is the backstop for a dialog that the dismissal at its start did not catch, and it closes
  the case the lookahead found on macOS 26, where a tab switch to the opener left the pop-up reading as fullscreen and
  the bound offered Replace Page. A page a closed tab left in WebKit's window is known by its process id and follows the
  same rule, since its End Page would end the opener's page too.
- 2026-12-20 (work-queue, best guess): In M4, the dismissal waits one main-actor turn after the dialog starts, and
  checks the rule again then. A dialog announces its start from inside the dialog list's change, and a dismissal there
  would change the list under the change that announced it.
- 2026-12-20 (work-queue, best guess): In M4, a dialog is dismissed at its start only while a page of its process holds
  a screen: in fullscreen, with WebKit's window up, on any Space. A pop-up whose window a tab switch took away leaves
  the dialog for the user, who can reach its card.
- 2026-12-20 (work-queue, best guess): In M4, an opener that waits to be rebuilt after a run is rebuilt instead of
  dismissed, as the user's own answer would rebuild it, so its scripted page never resumes on the answer. That rebuild
  follows M3's rule for a tab with its own dialog, which ends a shared process, and so ends the fullscreen page with it.
- 2026-12-20 (work-queue, best guess): In M4, the notice is the pane's load-failure strip with a new cause, labelled
  "Dialog dismissed", with no Choose Another button, beside the status bar's warning. It is the only pane surface that
  announces to VoiceOver. It names the tab to the user only, so no program reads a title through it.
- 2026-12-20 (work-queue, override pending): In M4's fix round, "What happens to a blocked page in fullscreen?" gets a
  pending override. An opener whose run ended while its dialog waited is rebuilt, by M3's rule that the user kept, and
  not dismissed. The rebuild ends the shared process, so the fullscreen page ends too, against the decision's "nothing
  dies". The notice for that branch now says the tab was rebuilt and the fullscreen page ended. The review found the
  notice had said only that a dialog was dismissed. How a session reaches this branch is not probed: the tab joins the
  rebuild list only at run end, while its dialog already waits, so a page of its process must reach a screen later.
- 2026-12-20 (work-queue, override pending): In M4's fix round, a second pending override on the same decision. The
  dismissal happens only while the page's fullscreen window is on screen, which narrows "While a page in the dialog's
  process is fullscreen". Once that window is gone the card is reachable and nothing covers the screen.
- 2026-12-20: The user kept "Do run end and the hang bound use the same rule?" as built, and accepted its known limit.
  The run asked how run end should treat a run pop-up's process that a spared opener shares, when the pop-up keeps
  running. The user answered "Ok, so don't kill the process, right?". The decision said "Dropping its view ends its
  document without the kill." M3's probes showed that is wrong: the code of a run pop-up that is busy, or waits inside
  its opener's dialog, keeps running in the spared process after its view is dropped. That sentence now names the
  exception, and "Leaves undone" names the limit. The decision's direction is unchanged.
- 2026-12-20 (work-queue): Correction of fact in Impacts, found in the final review. The first bullet said M4 relies
  on UTERM-078's "What ends a fullscreen when uniterm or the user asks, and the page does not answer?". M4 changes that
  decision, so the bullet says so, and UTERM-078 carries a superseded-in-part marker on it.

## References

- `spec/bugs/20261206-accessibility-stalls-while-a-page-waits-in-a-dialog.md`
