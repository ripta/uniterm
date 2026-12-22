# UTERM-078: A Page May Enter Fullscreen Under a Bound

**Status:** implemented
**Created:** 2026-12-10
**Updated:** 2026-12-20

## Dependencies

- UTERM-019, which says trusted input carries user activation and lets a page enter fullscreen
- UTERM-075, whose budget bounds how often a controller takes the user's keyboard or screen

## Impacts

- UTERM-080 — M2, and "What ends a fullscreen when uniterm or the user asks, and the page does not answer?". UTERM-080
  M4 depends on M2. When another tab's dialog blocks a fullscreen page's content process, it dismisses that dialog while
  WebKit's window is up, since a probe showed that the exit waits for the dialog. M4 also changes that decision: the
  10 s bound never offers Replace Page or End Page for a page whose process serves another tab's dialog.

## ADR Deviations

None.

## Summary

A browser page can enter fullscreen when the user's own click asks for it. A page a controller drives can enter it only
under a bound, so a controller cannot take the screen in a loop.

## Motivation

Five places say a page may enter fullscreen on trusted input. They are UTERM-019, the review text in
`ControllerReviewText.swift`, the policy text in `ControllerPolicy.swift`, the command docs in
`BrowserApplet+Remote.swift`, and "Input" in `docs/scripting.md`. No tab allows it. `BrowserTab.makeWebView()` never
sets `isElementFullscreenEnabled`, and WebKit leaves it off. A page's `requestFullscreen()` is refused for the user's own
click too.

The one-line fix is to turn the preference on. It ships an unbounded path. A controller could loop `requestFullscreen()`
and take the screen back after every Esc. ADR-14 P15 says every effect a program can use carries a bound. UTERM-075 says
a path added later takes the kind of its effect.

Reading the code on 2026-12-10 turned up more than the preference.

- A user's click and a controller's click both reach `BrowserWebView.mouseUp` and fire the same `onMouseUp`.
  `SynthesizedEvents.contains` marks a controller's event. Since "Spend a program's opening budget for a tab its input
  opens", the tab can tell them apart: `BrowserTab.deliver` sets `programInput` to the command's budget source, and the
  user's own mouse or key input clears it.
- WebKit has no delegate call that vetoes a fullscreen request. The macOS SDK's public API holds only
  `isElementFullscreenEnabled`, the KVO-observable `fullscreenState`, and `closeAllMediaPresentationsWithCompletionHandler:`.
  Turning the preference off on a live page does refuse the next request. See the design review's facts below.
- The host's `applet(_:take:for:move:)` gate charges a turn when `move` returns true, and refuses when none is left. A
  charge with `move` returning true needs no new host method. The preference switch and the limit line do need two: a
  silent read of how long until a turn, and a note of a refusal that spends nothing. Amended 2026-12-20; see Decision
  Log. `place-window` differs: it pays first with `payTurn`, and refunds the turn when the full-screen transition
  fails. Neither call is on the `Applet` protocol.
- The fix needs the command's budget source carried from a click and from `run-gesture-script` into the tab, with a bound
  on how long it stays valid.

The open bug this proposal named, `20261207-controller-click-opens-pop-ups-with-no-budget`, was fixed on 2026-12-12. Its
fix built the carried source for a click, a scroll, a key press, and typed text. It did not build a time bound, or a
source for `run-gesture-script`.

### Facts checked on 2026-12-15

A standalone probe of `WKWebView` ran on macOS 26.7.3, with element fullscreen on. The `WKWebView.h` header documents the
first fact, and the probe agrees with it.

- While a page is fullscreen, WebKit puts a `WKFullScreenPlaceholderView` where the web view was, and moves the web view
  into a `WebCoreFullScreenWindow` of its own. This holds when the host window is in native full screen too.
- A synthesized click sent with `window.sendEvent` gives the page user activation, and the page enters. uniterm's
  controller click calls the web view's mouse handlers directly instead. UTERM-019 says that click carries activation
  too. The probe did not try that path.
- The public `evaluateJavaScript`, and `callAsyncJavaScript` in the page world or a client world, each let the page enter
  fullscreen with no click at all.
- uniterm's `run-script` uses a private evaluate with no activation, so it cannot enter. The one exception is the
  public `callAsyncJavaScript`, which `BrowserTab.runScript` uses on a build that lacks the private evaluate, and only
  for a controller that also holds browser input. That path can enter with no click.
- `run-gesture-script` runs through the private evaluate with `withUserGesture: true`. It sets no `programInput`, and no
  budget covers it. So a gesture script's `window.open` also opens a tab and spends no Opening turn today.
- A page capture's size script uses the public `evaluateJavaScript` in an isolated world. It gives the page nothing to
  enter fullscreen with. See the design review's facts below.
- `document.exitFullscreen()`, run through `evaluateJavaScript`, leaves fullscreen and puts the web view back in the
  host's view. So does Esc sent to WebKit's fullscreen window.
- `closeAllMediaPresentationsWithCompletionHandler:` leaves fullscreen, and leaves the web view with no superview and
  no window. Sent while the state still reads entering, it also leaves `fullscreenState` at entering for good.
- `document.exitFullscreen()` sent while the state reads entering is refused with "Not in fullscreen", and the page
  goes on into fullscreen. The state reads entering about 0.07 s after the request and in fullscreen about 0.6 s after
  that. An exit from in fullscreen takes about 0.65 s.
- A `confirm()` while the page is fullscreen ends fullscreen at once. WebKit pulls the web view out of its window, and
  after the dialog the web view has no superview and no window. The host's dialog card then shows over an empty pane.
- A host `removeFromSuperview` while the page is fullscreen takes the web view out of WebKit's window. The exit then
  leaves it with no superview, and adding it back works. `BrowserView.show(page:)` and `BrowserTab.detach` both call
  `removeFromSuperview`. Their triggers include a tab switch, a tab close, a closed or hung content process, and a run's
  end.

### Facts checked in the design review, 2026-12-15

Six more runs of a standalone `WKWebView` probe, on macOS 26.7.3.

- A click handed straight to the web view's mouse handlers, as uniterm's controller click is, lets the page enter. So
  does the private evaluate with a user gesture.
- An entry uses up the page's activation. A page that asked again the moment it left was refused, with "Cannot request
  fullscreen without transient activation", whichever way the host had ended the fullscreen. So one activation gives at
  most one entry. An activation the page does not use lasted 5.0 s.
- The public evaluate and `callAsyncJavaScript` give activation only while the script runs. A visible page that polled
  every 20 ms never saw it afterwards. So the capture size script and the right-click address lookup, which run no page
  code, are not ways in. A `run-script` through the public call is one, since the program writes that script. One
  earlier run read activation as active in a hidden document. It did not recur on a visible page, and a hidden document
  cannot enter.
- `cancelOperation(nil)` sent to the web view's window is what the user's Esc does. It left fullscreen about 0.7 s after
  it was sent. Sent while the state still read entering, it took effect as soon as the entry finished. It put the web
  view back in the host's view, with its layout constraints in force, also after the host window was resized meanwhile.
- `closeAllMediaPresentations` left the web view with no superview one second later, as the first probe found.
- No request leaves fullscreen while the page's process is busy. `cancelOperation`, `document.exitFullscreen()`, and
  `closeAllMediaPresentations` each waited until the page answered, up to 8 s in these runs. A second
  `cancelOperation` did not help. Ending the content process did. Three seconds later WebKit's window was gone, and the
  web view had no superview.
- A host `removeFromSuperview` with no exit asked leaves WebKit's fullscreen window up with no page in it, and the state
  stays in fullscreen. `closeAllMediaPresentations` in the same turn as the removal closed the window cleanly. The view
  could then be added back and could enter again.

- Turning `isElementFullscreenEnabled` off on a live page refuses the next request before anything shows, with
  "Fullscreen API is disabled". It held for a click sent in the same turn, for a gesture script, and for a page that
  asked 1 s after its click when the preference went off 0.3 s after it. `document.fullscreenEnabled` still reads
  true. Turning it back on works at once. On macOS 26.6.2 (25G83), probed 2026-12-20, that holds for a page that
  touched `Element` and `Document` before the preference went off, such as one with a script of its own, or one where
  uniterm's own script touches them at document start. For a page that had not, `requestFullscreen` and
  `document.fullscreenEnabled` read undefined once the preference went off, and stayed so after it came back, with no
  `fullscreenerror`. WebKit builds a prototype's members when it is first touched and leaves out what the preference
  hides then. A document or frame made while the preference was off never has them. Amended 2026-12-20; see Decision
  Log. WebKit does not call uniterm when it refuses, but the page's document fires `fullscreenerror`, and a listener
  in a client world hears it.
- A pop-up's web view holds the same `WKPreferences` object as its opener's. Turning fullscreen off in one turned it off
  in the other.
- The user's Esc reaches the web view's `keyDown` while the page is fullscreen, also while its process is busy.
- A click sent while the page is fullscreen gives a new activation, and it is still live after Esc ends that fullscreen.
  The page's request in that instant was refused only because its document still read hidden.
- `closeAllMediaPresentations` and a removal in the same turn, while the state read entering, ended at not in
  fullscreen in three runs. In the one run that tried again on a visible page, the page entered normally. The first
  probe's stuck state came from the same call with no removal.
- Turning the preference off while a page was fullscreen did not end the fullscreen, and Esc then worked.
- Bringing the host's window forward does not leave a busy page's fullscreen. 1.5 s after `makeKeyAndOrderFront` and
  `NSApp.activate()`, the window was key but not on the active Space. WebKit's window still covered the screen, and the
  user's typing would have gone to the hidden window.
- The user's own typing reached the probe window during one earlier run, so that run's other readings are not used.

More paths than a click give a page activation for a program. Read in the code on 2026-12-15:

- `click`, `scroll`, `press-key`, and `type-text` go through `BrowserTab.deliver`, which marks the tab.
- `run-gesture-script`, `evaluate-on-frame` with `gesture`, and the raw inspector's `emulateUserGesture` do not mark it.
- `run-script` does so only on a build where the private evaluate is missing. `BrowserApplet.runScript` picks the public
  call only then. Motivation's probe facts said it happens whenever the controller also holds browser input.
- Each of these needs the browser input permission.
- The command carries its budget source. The tab's owner record does not, so the source is known only from a command.

The bug is filed as `spec/bugs/20261206-page-fullscreen-is-promised-and-never-enabled.md`.

## Design Decisions (Settled)

### Does a page get fullscreen at all?

Decision: yes. Every browser tab, pop-ups included, has element fullscreen on, under the bound the other decisions
settle for a program. The user's own click on a page's fullscreen button works, and so does a program's input.

Rationale: UTERM-019's "Trusted input" promises it, and the fix for code that breaks its documented contract is to
restore the contract. Leaving it off would make the five texts true and keep the button dead for the user's own click.
It would also withdraw a decision the user kept. Turning it on only in tabs no program owns would make the same click
act differently by tab, with nothing to say why.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### May a program's input put a page fullscreen?

Decision: yes, under a budget. A program's click on a page's fullscreen button works as the user's does, and a program
that keeps asking runs out of turns.

Rationale: the user said on 2026-12-15 that "fullscreen must work" and is "non-negotiable", when asked whether scripts
should be able to put a page fullscreen. The other choices were the user's own input only, and no bound.

**Decided by:** user, 2026-12-15

### How does a controller-caused entry meet P15?

Decision: an entry that answers a program spends one Opening turn of its budget, and a program with no turn left is
refused before anything shows.

- The charge happens each time `fullscreenState` reads entering, through the host's gate. Every entry pays, whatever else
  its input already paid for.
- While the page's latest input is a program's and that program has no Opening turn left, the tab's element fullscreen
  preference is off. uniterm changes the preference only while the page is out of fullscreen. It comes back on at the user's next input, or when the program has a turn again.
- A script of uniterm's own runs in the page's world in every frame at document start, while the preference is on, and
  touches `Element` and `Document`, so the page keeps its fullscreen functions through the stretch.
- A load that replaces the tab's document turns the preference on for itself, so the new document has the functions.
  uniterm waits first until the page has handled all the activation the program sent, uses up what is left, and reads
  that the page holds none. When it cannot read that within 1 s, the load runs with the preference off. A frame's load, a
  new window, and a step within the document never turn it on.
- The end of that load puts the preference back, also when the server sent the load elsewhere, and so do 10 s of a load
  that does not end. The program's next input, and the user's, put it back at once.
- An entry the gate refuses anyway, because the last turn went elsewhere in between, is ended.
- A refused request posts UTERM-075's limit line. A `fullscreenerror` listener in a client world reports it.
- Each tab's web view has its own preferences, so a pop-up and its opener never switch each other.

Rationale: charging and then ending the fullscreen is no bound. A refused entry costs nothing and shows for about 1.3 s,
so a program that clicks again each time holds the screen. A new budget kind would give a program 6 more takings, and
UTERM-075 says a later path takes the kind of its effect. UTERM-075's "One command spends one turn" bounds what a
command opens at once. It does not fit here: a double click or typed text gives the page several activations, and each
one can take the screen back after an Esc. `place-window` already pays Opening to go full screen. Allowing
only the user's own input would make a program's click do less than the user's, against UTERM-019. Recording a deviation
keeps the loop.

Amended 2026-12-20; see Decision Log.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### How does the tab know an entry answers a program?

Decision: every call that gives a page activation for a program marks the tab, through one function that requires the
command's budget source. The calls are a click, a scroll, a key press, typed text, `run-gesture-script`,
`evaluate-on-frame` with `gesture`, the raw inspector's `emulateUserGesture`, and a `run-script` through WebKit's public
call. The mark is set where the events or the script are sent, not where the command arrives.

- The user's own mouse button or key press clears the mark, except Esc. A new web view starts with none.
- The mark does not expire.

Rationale: Esc gives a page no activation. If it cleared the mark, a program could click inside a fullscreen it paid for,
and the page could take the screen back after each Esc for free. An expiry has the same kind of hole: a page that asks
and then keeps its process busy is reported late. Marking every command of any kind would charge a program that only
reads the tab for the user's own click.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### May the tab remember that its latest input came from a program?

Decision: yes. The tab keeps the program's identity from the command until the user's next click or key press in the
page, other than Esc. What the user opens by VoiceOver after a program's input counts as the program's.

Rationale: uniterm hears of a tab or a fullscreen later, with no word on who caused it. Without this state it cannot tell
a program's from the user's. This also confirms that part of the pop-up fix of 2026-12-12, which was a best guess.

**Decided by:** user, 2026-12-15

### Does a tab opened by a program's gesture script spend a turn?

Decision: yes. A tab that a page opens in answer to a program's script with user activation spends one Opening turn, as a
tab opened by a program's click does.

Rationale: the effect is the same, and the mark on the tab already covers it. Today such tabs cost the program nothing.

**Decided by:** user, 2026-12-15

### What does uniterm do when it takes a fullscreen page's view off screen, or WebKit leaves it out?

Decision: all of these.

- A page taken out of the pane leaves fullscreen in the same turn, with `closeAllMediaPresentations`. This covers a tab
  switch, a tab close, a rebuild, and a lost process. Showing the view that already shows removes nothing, so closing a
  background tab leaves the selected tab's fullscreen alone.
- uniterm does not pull the web view out of WebKit's window, and holds no closed one. The view stays where WebKit put it
  until WebKit has ended the exit, and goes then. A page still on its way in is closed once it is in, or after 5 s.
- The pane lays the web view out with no constraint that WebKit could save and activate later.
- The tab watches `fullscreenState`. When it reads not in fullscreen and the selected tab's web view is not in the pane,
  the pane shows it again. This covers a page dialog.

Rationale: WebKit's exit goes on after the call, and crashes the app when the web view is gone before it ends. Watching
alone leaves WebKit's empty window over the screen after a tab switch. Ending on removal alone leaves
an empty pane under a dialog card. Holding the tab switch until the page has left was weighed for a page that is still
entering. It would let a busy page hold up the user's tab switch, and the probe saw the same-turn call settle there.

Amended 2026-12-20; see Decision Log.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### What ends a fullscreen when uniterm or the user asks, and the page does not answer?

Decision: uniterm asks the page to leave, waits 10 s, then asks the user about the page on a panel over it.

- For an entry the budget refuses late, uniterm sends `cancelOperation` to the web view's window. The user's own Esc
  stays WebKit's.
- One bound of 10 s covers every request to leave: the user's Esc, a late refusal, and a view taken off screen. Only the
  page leaving fullscreen ends it.
- An Esc in WebKit's window is the page's. One in the pane's window, which other panes share, is the page's only while
  the page covers the screen the user sees, or after "Keep Waiting".
- When it runs out, a small panel over the fullscreen page says that the page is not answering, and offers "Replace Page"
  and "Keep Waiting". "Replace Page" ends the page's process, as Reload on a hung tab does, and that frees the screen.
  "Keep Waiting" closes the panel, and the user's next Esc starts a new 10 s.
- A page that waits in its own dialog, with WebKit's window gone, is not asked about. The 10 s start over instead. A
  debugger's pause does not count as a dialog.
- uniterm's panels already show over its own full-screen windows. None has been tried over WebKit's. M1's first check
  tries it. If the panel does not show there, uniterm ends the page's process when the 10 s run out, with no question.

A tab switch away from a busy page takes WebKit's window off the screen at once. On macOS 26 the page still reads
fullscreen until it answers, so the panel shows after 10 s. On macOS 27 the fullscreen ends at the switch, and nothing is
asked. "Replace Page" on a tab that is no longer selected ends its page, and the tab loads again when the user selects
it, as a lost background tab does.

The panel takes the keyboard only on the Space the page covers. A closed page is watched only while WebKit's window is
up, on any Space. The watch looks every 500 ms, and ends once that window is gone. That meets ADR-05 P4. What stays alive
shows in a window of its own, and closing the page takes that window away. If it ever does not, the 10 s bound asks the
user, and only their own "Keep Waiting" lets the page go on. The watch holds no web view, and it is the only way back.

Amended 2026-12-20; see Decision Log.
Superseded in part by UTERM-080; see Decision Log.

Rationale: bringing uniterm's window forward leaves the page over it, as a probe showed. Ending the process at 10 s with
no question would discard work, so it is only the fallback. Ending the process freed the screen in a probe where the web
view was still in WebKit's window. The case after a tab switch was not probed, so M1 checks it. A page that blocks for
12 s on an export is only busy, and Esc asks to leave fullscreen, not to drop the page. `cancelOperation` alone leaves a
frozen screen with nothing on it that says how to leave. `document.exitFullscreen()` and `closeAllMediaPresentations` wait on a busy page
too, and each fails while the page is entering. With no change, a late refusal has no way to end.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### Does the way out of a busy page cover pages no program touched?

Decision: yes. The 10 s bound and the panel cover every fullscreen page, whoever put it there.

Rationale: the user chose this over covering only pages a program drove. A page the user put fullscreen can freeze too,
and nothing on screen would say how to leave.

**Decided by:** user, 2026-12-15

### What happens when no panel can show over a busy fullscreen page?

Decision: uniterm ends the page's process when the 10 s run out, with no question. The tab can load the page again.

Rationale: the user chose this over stopping to ask once the check fails, and over leaving the page alone. Unsaved work in
the page is lost, and no program can hold the screen with a busy page.

**Decided by:** user, 2026-12-15

## Design Decisions (Open)

None.

## Risks

- **WebKit moves the web view while it is fullscreen** — likelihood: high, impact: high. The probe confirmed it, and
  three exits leave the web view with no superview. Mitigation: "What does uniterm do when it takes a fullscreen page's
  view off screen, or WebKit leaves it out?", and a hand check that enters fullscreen, selects another tab, closes the
  tab, and resizes the pane after exit, with uniterm's window in native full screen and without.
- **A late refusal shows the page fullscreen before it ends** — likelihood: low, impact: low. It needs the program's last
  turn to go elsewhere between its input and the entry. It shows for about 1.3 s. Mitigation: the preference refuses
  every other entry past the budget.
- **A busy page holds the screen** — likelihood: low, impact: high. Every request to leave waits on the page's process.
  Mitigation: the 10 s bound, whose panel and fallback both end the page's process, which frees the screen.
- **A web view sticks at entering** — likelihood: low, impact: medium. Ending a fullscreen while the page is still
  entering left the state at entering for good in one probe, with no removal. Three runs that also removed the view
  settled. A stuck view would hide the next entry from the charge. Mitigation: uniterm makes that call for an entering
  page only once it is in, or after 5 s, and M2 checks a later entry.
- **A program uses the user's own click** — likelihood: low, impact: low. A program with browser script can add a listener
  that asks for fullscreen on the user's next click in that page. The entry counts as the user's and costs nothing.
  Accepted: each one needs a real click or key press, so it cannot loop, and Esc ends it.
- **A fullscreen page hides uniterm's own signs** — likelihood: low, impact: high. The address bar, the control badge, and
  the limit line are covered, so a page could imitate a sign-in screen. Whether WebKit shows a notice of its own was not
  checked. Accepted: entry needs a click or a key press, and Esc always asks to leave.
- **Turning the preference off on a live page may stop working in a later macOS** — likelihood: low, impact: medium. No
  header promises it. Mitigation: a test that fails when a page enters with the preference off, and the charge on entry,
  which still ends a refused one.

## Milestones

### M1: A tab knows when a program acted last

**Status:** DONE

- The As built block records, before anything else is built, whether a uniterm panel shows over a busy fullscreen page and
  takes a click and a key there, also after the web view was taken off screen. It also records whether ending the process
  then closes WebKit's window. The first result picks the panel or the fallback for M2. If ending the process leaves the
  window up, that decision reopens with the user before M2 starts
- A tab that a page opens in answer to `run-gesture-script`, `evaluate-on-frame` with `gesture`, or the raw inspector's
  `emulateUserGesture` spends one Opening turn, and does not open when none is left
- A call that gives a page activation without naming a budget source does not compile
- A script that waits before it is sent, such as behind a service worker fetch, still marks the tab when it runs
- The user's click or key press clears the mark, Esc does not, and a rebuilt web view starts with none
- `docs/scripting.md` names the script paths in the `opening` row, and no longer says input is the only way to give a page
  user activation

**As built:**

- The probe ran first, before anything else was built. It was a standalone AppKit program in the `uniterm-ui` VM, on
  macOS 26.6.2 (build 25G83) with Xcode 26.6 (17F113), on a 1024 by 768 display. It was deleted afterwards and is in no
  commit. The user's Mac and the 2026-12-15 probes ran newer builds, so none of this covers them.
- Method: a `WKWebView` with `isElementFullscreenEnabled` on. The public `evaluateJavaScript` called
  `requestFullscreen()`, and the page was in fullscreen within 0.8 s. A `setTimeout` script then held the page's main
  thread for 90 s, and `fullscreenState` read in fullscreen from then until the process ended. The panel was an
  `NSPanel` with the title bar and utility styles, floating level, `canJoinAllSpaces` and `fullScreenAuxiliary`,
  `hidesOnDeactivate` off, shown with `makeKeyAndOrderFront` and `NSApp.activate()` 1.5 s after the page went busy. A
  button and a text field sat in it. The click was a `CGEvent` mouse move, down, and up posted to the HID tap at the
  button, and the keys were two key presses posted the same way, with the field first responder. The process was ended
  by SIGKILL to the id `_webProcessIdentifier` gave. WebKit's window was read from `CGWindowListCopyWindowInfo` and
  `NSApp.windows`. One run per case.
- These are readings on one build, macOS 26.6.2 (25G83), with one run per case, synthetic events, no other app in
  front, and uniterm's window not in native full screen. None of it is a measurement of the user's Mac.
- Reading. Selected tab, busy page in fullscreen: the panel was the frontmost on-screen window of the process at
  layer 3, above `WebCoreFullScreenWindow` at layer 0. The button's action fired on the click. The text field took
  both keys, and the panel was the key window. After the process was ended, the state read not in fullscreen within
  3 s, and WebKit's window was off the on-screen list.
- Reading. Web view taken off screen with `removeFromSuperview` alone, page busy: WebKit's fullscreen window stayed on
  screen with the panel above it. The click and both keys worked. After the process was ended, the window was off the
  on-screen list within 3 s.
- Reading. Web view taken off screen with `removeFromSuperview` and `closeAllMediaPresentations` in the same turn,
  page busy: WebKit's fullscreen window was already off the on-screen list when the panel showed, 1.5 s later and 3 s
  after the removal, so the run cannot say that ending the process closed it. `fullscreenState` still read in
  fullscreen, and the close's completion handler ran only when the process ended. The panel took the click and both
  keys. After the process was ended, the state read not in fullscreen.
- So on that build the panel showed over a busy fullscreen page and took a click and a key, selected or off screen,
  and M2 builds the panel, not the fallback. In the two cases where WebKit's window was still up, ending the process
  was followed by the window leaving, so the decision on what ends a fullscreen stands and nothing reopens with the
  user.
- Inferred, not measured. The page's busy state is inferred from the 90 s loop and the unchanged state, with no second
  request to the page. VoiceOver was not tried. The same-turn close freeing the screen of a busy page is one build's
  reading, since the 2026-12-15 probes said a busy page leaves the window up. M2's hand check covers the user's Mac.
- The mark is set by one function on the tab that requires the command's budget source. A click, a scroll, a key
  press, and typed text mark through it, as before. `run-gesture-script` marks as it sends, and so does a
  `run-script` that uniterm runs through WebKit's public call. The script route is now a type with a private and a
  public case, and the public one names its source, so a script call that gives activation and names none does not
  compile. A test that runs a script through the public call with no program says so with a nil source.
- What the types enforce and what is checked at runtime. The compiler requires every inspector entry point that can
  send a command, `transmit`, `debugOperation`, and the debugger's `send`, to state its activation, with no default, so
  a caller that forgets it does not compile. It also requires the route and the private evaluate to state theirs. It
  cannot tell whether the activation matches the command's contents. That is checked at runtime. An operation that
  asks for a gesture with no program named is refused before it is sent, and raw admission refuses
  `emulateUserGesture` for a caller that does not hold browser input.
- The inspector's `gesture` flag is replaced by a type that is either none or for a program with its mark. The mark runs
  when the operation goes to the bridge, after the debugger's ordering wait, so a queued evaluation marks when it is
  sent. `evaluate-on-frame` with `gesture` and the raw `emulateUserGesture` use it. Raw reads the message's own
  `emulateUserGesture` value and not the flag that says the controller holds browser input, and it marks for a worker
  target too. An operation that asks for a gesture with no program named is refused before it is sent.
- The user's mouse buttons clear the mark, the middle one included, since it now notes the input before the history
  button check. Esc does not clear it. A scroll does not. A rebuilt web view starts with none.
- `docs/scripting.md` names the script paths in the `opening` row, the Input section, and the three commands, and says
  how the mark ends.
- The private evaluate that `run-gesture-script` uses takes the same type, so every call that gives the page activation
  names a program or none. It checks the private call first and then marks, so a refused call marks nothing.
- The adapter digest changed with the inspector sources, so the WebKit smoke run was repeated in the VM and its record is
  in the tree. The record keeps entries only for the current adapter, so it now covers build 25G83 and no longer
  25G342. The private capabilities are off on 25G342 until a smoke run there. Each capability's result on 25G83 matches
  the old 25G342 entry: debugger, console, network, raw, gesture script, device scale, resource loads, and profiler
  pass, and heap snapshot, network throttle, and timezone fail as before.
- The smoke check "a resume runs the page again" failed on 25G83, and on the base commit too. The cause was the check.
  WebKit refuses `evaluateJavaScript` on a page paused in the debugger with "Cannot execute JavaScript in this
  document", and the check mapped that to a count of -1. The first read was -1, so the baseline was -1. The resumed
  page ran one tick and paused again at the breakpoint before the first poll, so every later read failed the same way.
  The page did run: the counter read in the paused frame went from 2 to 3, and a second pause arrived. The check now
  reads the counter in the paused frame before the resume and at the next pause. It is not a retry, a longer wait, or a
  weaker assertion.

### M2: Fullscreen works, and neither a program nor a busy page can keep the screen

**Status:** DONE

- The user's click on a page's fullscreen button fills the screen, and Esc brings the page back into its pane with its
  layout and keyboard focus. This holds in a pop-up, and with uniterm's window in native full screen
- A program's click does the same and spends one Opening turn. A double click that enters twice spends two
- An entry paid with the last turn stays until the page or the user ends it
- A program with no Opening turn gets no fullscreen and nothing shows. The limit line posts once for the stretch
- The user's click enters fullscreen right after a program was refused, and a refused program can enter once a turn
  is back
- A refused request spends nothing, also when a turn refilled meanwhile. The limit line posts only for a budget refusal,
  also for a player in a cross-origin frame. Switching the preference posts nothing
- A program that clicks inside a fullscreen it paid for cannot take the screen back for free after the user's Esc
- Turning fullscreen off for a tab never changes its pop-up or its opener, and a pop-up opened during an inspector watch
  does not keep developer extras on
- An entry refused late is ended, and the page is back in its pane
- A tab switch, a tab close, a rebuild, and a lost process each end the fullscreen, also while the page is still
  entering, and leave no empty window. The tab can enter again afterwards
- Closing a background tab leaves the selected tab's fullscreen alone
- A page dialog in fullscreen leaves the page in its pane under the card, and after the answer
- The hand check in "WebKit moves the web view while it is fullscreen" passes
- `docs/scripting.md` says what a fullscreen spends. The four texts in the app stay true as written
- After the user's Esc or a late refusal, a page that has not left in 10 s shows the panel over it, and the user can answer
  by mouse, by keyboard, and with VoiceOver
- "Keep Waiting" ends nothing. "Replace Page" gives the screen back and loads the page again in the pane. The panel goes
  away when the page leaves fullscreen on its own
- A program that fills the screen with a busy page and then selects another tab cannot keep the screen. The screen comes back
  at the switch, and a page still held in fullscreen is asked about after 10 s
- The panel asks whether or not the page holds unsent input. When macOS does not let uniterm end the process, the user is
  told, and nothing claims success
- After "Keep Waiting", the user's next Esc starts a new 10 s, also when the tab is no longer selected. Selecting the tab
  again neither ends nor restarts a running 10 s
- Closing a tab or pane with a busy fullscreen page gives the screen back within the bound, also when a live tab shares the
  process or the page blocks without using the processor. The panel promises no reload there, and nothing crashes when the
  process ends
- With the fallback only: an Esc the page used for itself, such as to cancel an input method, never ends a page that still
  answers
- A second Esc does not restart the 10 s, a callback from the page does not end them, and a program's Esc does not start
  them
- A fullscreen page paused in a program's debugger gives the screen back too
- The panel does not show over another app the user has moved to
- The bug file is closed

**As built:**

- Probes ran in the `uniterm-ui` VM on macOS 26.6.2 (25G83) with Xcode 26.6, as standalone AppKit programs that were
  deleted afterwards. Each case ran once with synthetic input. None of it measures the user's Mac, a newer build.
  - A page whose first look at `Element` and `Document` came after the preference went off lost its fullscreen functions
    for good. A page that looked before, or that uniterm's own page-world script looked for at document start, kept
    them. The cause is the prototype, and not the macOS build.
  - A document made while the preference was off has no functions. Turning the preference on at the navigation action
    gave them to a same-site load and a cross-site load. Turning it on at the response was too late for a cross-site
    one.
  - With the preference on, a page whose click had given it activation entered fullscreen 1 s into a load that
    stalled. So a load may turn it on only once that activation is gone.
  - The video call `webkitEnterFullscreen` threw with the preference off and showed nothing with it on, so whether a
    video can fill the screen past the bound is not known.
- The panel is built, as M1's result chose, so the bullet that begins "With the fallback only" does not apply.
- What turns fullscreen on for a load. WebKit takes a page's activation away when a script of its public evaluate ends,
  so an empty script uses up what the page holds. The private evaluate then reads that nothing is left. On a macOS build
  with no compatibility record for that private call, a load never turns the preference on.
- The first build let a program with no turn in. In a UI test its page lingered over the first press of a double click,
  added a frame at the second, asked 600 ms later, and got fullscreen. The same test passes now for a double click,
  typed text, and a gesture script. The raw inspector's gesture and `evaluate-on-frame` are counted the same way, which
  package tests check, and no UI test drives them.
- The limit line counts one report for each failure, and none from the user's next input on. A test that failed once had
  found the product at fault: the user's own failed request, within 0.5 s of the click, was called the program's.
- Why closing a fullscreen page crashed the app. WebKit's exit goes on after the close, and it uses the closed page with
  no check that it is there. Eleven crash dumps were read, all from runs with no closed view held. Nine came from runs
  with zombies on, and two from earlier runs without them. They show three forms:
  - The freed object was the closed web view, in five dumps, four of them with zombies on. The log of those four reads
    `-[BrowserApplet.BrowserWebView nsli_layoutEngine]: message sent to deallocated instance`, under
    `+[NSLayoutConstraint _addOrRemoveConstraints:activate:]`. WebKit saves the constraints of the web view's superview
    on entry and activates them as the exit ends, and a constraint does not keep the views it names.
  - WebKit read through a null pointer, at address 0x449, in four dumps, one step earlier in the same exit. By its
    source, that is the closed page. The dumps do not name it.
  - WebKit dropped its answer to the page's request as its fullscreen controller went, in two dumps, one of them with
    zombies on, and touched an object that was already deleted. It takes a close while WebKit's window is on its way in.
- The fix. Laying the page out with no constraint of the pane's removes the first. It does not touch the other two,
  which need the page to outlast the exit. So the web view is no longer pulled out of WebKit's window, and it goes when
  WebKit has ended the exit. WebKit takes its placeholder out of the page's slot as the last step, which is the sign.
  uniterm keeps the empty slot until then, and no reference to the view.
- How long a closed view lives in WebKit's window, measured with zombies on: 10 to 90 ms for a page in fullscreen or on
  its way out, about 0.6 s for one whose process had died, and 0.6 to 1.1 s for one still on its way in. A page that is
  on its way in and too busy to answer is closed after 5 s. That is before the app ends a spinning process, at 10 s.
- Proof by the mechanism: with zombies on, 28 closings sent no message to a freed object, and all 28 views were freed.
  With the old layout and no closed view held, 8 of 21 runs of one closing each crashed under zombies. With the new
  layout alone, 1 of 18 did.
- Counts with no debugger and no zombies, in three tests that close eight pages between them: 30 of 30 passed with
  the fix, and 3 of 15 without it. With the new layout alone, 12 of 15 passed. Five of the twelve failures without it were
  a closed page that WebKit had put back over its opener.
- The closing tests now wait until the app watches no closed page, no closed view is left, and, for a page with a process
  of its own, that process has ended. Only then do they check the app. They cover a page that closes itself on its way
  in, in fullscreen, twice on its way out, and just after, each also in a busy form where that differs. They also cover a
  closed tab, pane, and window over a busy page, a run's end, a lost process, and a hidden app.
- End Page cannot be shown with WebKit's window still up. Closing a page now takes that window away in under 0.1 s,
  however busy the page is, so nothing is left to ask about. The package tests cover the question and its answers.
- A page dialog in fullscreen leaves the state at entering for as long as the page waits, with the web view in no
  window. The pane takes the view back as soon as it has none. Taking it back first counted as a request to leave, so the
  panel offered to replace a healthy page after 10 s. It starts no wait now. A tab switch under the card still does, since
  the page has to leave, and that wait asks nothing until the dialog is answered. The test looks 14 s into each.
- The user can swipe back to uniterm's Space while a page fills another. An Esc typed there asks the page nothing, and
  closing its tab from there takes the page's window away and ends the watch. UI tests swipe with the system's own
  shortcut to check both. No state was found in which the watch goes on after WebKit's window is gone.
- A new tab opened over a page's dialog kept the old tab's card. That was an older bug, found by the dialog test, and
  it is fixed.
- The native full screen test never left the normal window at first, since uniterm has no Control-Command-F. It now
  clicks the window's own button and reads the window's style mask before the page enters, and passes there.
- A program's activation that was sent before the user's input is told apart from what is sent after it, so a late answer
  to an old call or key never stands for a newer one. A call that the inspector refused counts as answered. One that
  timed out, or whose session ended, does not, since the page may still run it. The debugger named a timeout as a refusal
  at first, so its refusals did not count. A timeout has the name `timed-out` now, and scripts see it.
- What stays undone:
  - While a program is out of turns, a frame that loads has no fullscreen functions, and neither has a page loaded from
    one that was busy, or that never reported an input, such as a press on a disabled control. The user's click there
    does nothing until the page loads again. A press the page never reported, the user's included, keeps counting
    against the tab's later loads of that kind until its web view is built again.
  - A page that is closed on its way in, and answers only after the 5 s, keeps its web view until its process ends.
  - A page closed in the few milliseconds between its request and WebKit's first report of it is not seen as fullscreen,
    and is let go at once, as before.
  - A content process that dies in the time a closed view is still in WebKit's window was not tried on macOS 26.7, where
    CI once crashed on a closed view that was held.
- A program's key could reach the app menu, against UTERM-019. WebKit sends a key the page leaves unhandled back through
  the application, and a typed "d" and "e" ran Start Dictation and Emoji & Symbols. The Dictation dialog then covered
  four later tests of another class. The application now drops a program's key, ahead of pick mode, which a program's
  Esc would have ended. A user's own key ran neither item. The test is in `BrowserRemoteUITests`, apart from fullscreen.
- XCUITest hangs on a busy page in fullscreen, so those tests send keys and press buttons through the debug hook.
- Left to the user: VoiceOver on the panel, the hand check on real hardware, with uniterm's window in native full screen
  and without, and whether a newer macOS build behaves as the VM's did.
- Checks in the VM, on the tree after the row's review: the full `test-package` run had 7649 tests, 45 skipped and 0
  failures. The UI classes `BrowserFullscreenUITests` and `BrowserRemoteUITests` passed 35 tests with 0 failures, and
  the run reached no process outside the build. `BrowserUITests` and `BrowserPageUITests` passed before that review.
  `make lint` and `make check` pass.
- The WebKit smoke run was repeated, since the debugger's errors changed, and its 14 results match the old entry. A first
  run recorded the profiler as failed. WebKit's content process had crashed in its own JavaScript compiler while the
  page was profiled, so the run was made again.
- The bug `20261206-page-fullscreen-is-promised-and-never-enabled` is closed.

## Decision Log

- 2026-12-10: Drafted from the bug file after a triage run. The user chose to open a proposal over fixing it now, after
  the first estimate of one trivial decision proved wrong.
- 2026-12-15 (discovery run): A standalone `WKWebView` probe and a code trace checked the facts before design review.
  They are under "Facts checked on 2026-12-15". The milestone "M1: Check how WebKit holds the web view in fullscreen" was
  a design spike, which is not a milestone. The probe did its work, so it is removed. Correction of fact: Motivation
  said "Nothing in the tab can tell them apart." The pop-up fix gave the tab `programInput`. The option "Fix the pop-up
  bug first as its own change, then build on it" is removed, since that bug is fixed. Added: the pop-up gap in
  `run-gesture-script`, and two open questions, on `run-script` with browser input and on putting the web view back.
  No decision was made.
- 2026-12-15: Review start: 0 milestones, 0 settled decisions, 2 risks, no `**Live after:**` lines or row gates, no
  out-of-scope statements; the user asked for an autonomous review of the six open questions, at commit "Record what
  discovery found for the six draft proposals".
- 2026-12-15 (autonomous): The premise trace confirmed the problem. No tab enables element fullscreen, so the user's own
  click on a page's fullscreen button is refused. The review's own probe is under "Facts checked in the design review,
  2026-12-15". Three open questions on attribution became one. "What puts the web view back when fullscreen ends?" was
  widened to cover uniterm's own removals, and "What ends a fullscreen the budget refuses?" was added. Correction of
  fact: the probe facts said of the public `callAsyncJavaScript` that "`BrowserTab.runScript` uses when a controller also
  holds browser input". It is used only on a build that lacks the private evaluate.
- 2026-12-15 (autonomous): "Does a page get fullscreen at all?" settles as on in every tab, converged in one pass. The
  critique showed that nothing owned the user's own way out of a busy page, so the question on ending a refused
  fullscreen now covers it. Correction of fact: Motivation said "WebKit has no hook that vetoes a fullscreen request
  before it starts" and "The bound has to charge after the page enters and leave fullscreen when the budget refuses."
  A probe showed that turning the preference off on a live page refuses the request.
- 2026-12-15 (autonomous): Round 2 settled three questions, each converged in one pass on an option the critique
  proposed. "Charge an Opening turn on entry, and turn the preference off" gained the refill, the limit line, and the
  separate preferences. "Mark the tab in every command that gives the page activation" gained the Esc rule and the
  required source. "Both of the above" for a view taken off screen gained the same-view rule. Dissent left standing: the
  critique would hold a tab switch while the page is still entering. The rationale answers it.
- 2026-12-15 (autonomous, addition): The mark also covers pop-ups, so a gesture script's `window.open` spends an Opening
  turn. The Summary does not mention pop-ups. It extends UTERM-075's entry of 2026-12-12, a best guess the user has not
  ruled on.
- 2026-12-15 (autonomous): "What ends a fullscreen when uniterm or the user asks, and the page does not answer?" settles
  as ask, wait 10 s, then bring the window forward and ask the user, converged in one pass on the critique's own option.
  It is conditional on a check, and names the fallback. Correction of fact: the question said of Reload and close that
  "Each starts a 10 s bound, after which uniterm ends the page's process." Only Reload does, and it asks first when the
  page holds unsent input. A close ends the process only when it spins and no live tab shares it. Four risks are rated.
- 2026-12-15 (autonomous): Growth stop. Bounding a program's entry while still allowing it added special cases in round
  2: the preference switched by budget, its return on refill, the `fullscreenerror` listener, the Esc rule, and the
  late refusal. The whole-proposal critique and the milestones wait for the user's answer at the review gate.
- 2026-12-15: Review gate, first part. The user chose that the tab may remember that its latest input came from a
  program. The growth question, on how far a program's entry is allowed and bounded, is still open. The user asked how
  page fullscreen works first.
- 2026-12-15 (addition): The user chose that a tab opened by a program's gesture script spends an Opening turn.
- 2026-12-15: Review gate, growth question. The user kept a program's fullscreen, under a budget, with the five special
  cases the question named. The question was first answered with "How does clicking to fullscreen work?", then with
  "fullscreen must work" and "non-negotiable".
- 2026-12-15 (autonomous): Three milestones are written. The mark lands first, so fullscreen is never on without its
  bound.
- 2026-12-15 (autonomous): Whole-proposal critique, first pass. Fixes:
  - Every entry pays. The decision said "One command still spends one turn, so an input that opened a tab and entered
    fullscreen pays once." One double click gives two activations, so the second entry was free.
  - The preference changes only out of fullscreen, since its effect inside one is not known.
  - M3, "A busy page cannot keep the screen", is folded into M2. Between the two, a program could hold the screen with a
    busy page.
  - The fallback was "`cancelOperation` alone". It bounded nothing, so a failed check now goes to the user.
  - Three risks are added, and nine implementation findings became milestone checks.
- 2026-12-15 (autonomous): A last probe, run with the user's leave, settled the open fact. Bringing uniterm's window
  forward does not leave a busy fullscreen page. The decision said "uniterm brings its window forward and asks the
  browser's "Replace Page" question" and that a failed check goes to the user before M2. It now asks on a panel over the
  page, and ends the process when no panel can show there.
- 2026-12-15 (autonomous, addition): The 10 s bound and the "Replace Page" question also cover the user's own Esc on a
  page no program touched. Today that question follows only a reload or a navigation.
- 2026-12-15 (autonomous): Second pass, a re-check. It found that a tab switch away from a busy fullscreen page had no
  bound. The decision said "One bound of 10 s covers both" and accepted the case because "The user is in uniterm's window
  by then", which the last probe had disproved. The bound now covers every request to leave. Three checks are routed to
  M2.
- 2026-12-15 (autonomous, addition): A uniterm panel over WebKit's fullscreen window, and, where it cannot show, ending a
  page's process with no question after the user's own Esc, tab switch, or tab close. Unsent input in that page is lost.
- 2026-12-15 (autonomous): Third pass, a re-check, converged. One unproven case, ending the process after a tab switch,
  went to M1's first check with a stated consequence. Four checks were routed to M1 and M2.
- 2026-12-15 (autonomous): Risk review. Seven risks are rated, five with mitigations. Two are accepted, on the user's own
  click and on a page that covers uniterm's signs. None is high in both likelihood and impact without a mitigation.
- 2026-12-15 (addition): The user kept the 10 s bound and the panel on every fullscreen page, over only those a program
  drove.
- 2026-12-15: The user kept ending the page's process where no panel can show, over stopping to ask and over leaving the
  page alone.
- 2026-12-15: Review gate: kept all. No decision changed.
- 2026-12-15: Accepted by the user. No decision earns an ADR: the bound applies ADR-14 P15, and the rest is mechanism inside
  the browser applet.
- 2026-12-15: Impacts names UTERM-080, whose M4 depends on M2 and works inside the bound on leaving fullscreen. No
  decision changed.
- 2026-12-17: Scheduled as UTERM-078 M1-M2 in queue.md.
- 2026-12-20 (work-queue best guess): The host gains two methods, a silent read of how long until a program has an
  Opening turn and a note of a refusal that spends nothing. The Motivation said "A charge with `move` returning true
  needs no new host method." That holds for the charge only. The preference switch must read the budget without
  posting, and a refusal reported after a turn came back must post the limit line without spending. `take` with a
  `move` that returns false would post nothing then, and one that returns true would spend. The Motivation bullet is
  amended.
- 2026-12-20 (work-queue best guess): Correction of fact. "Turning it back on works at once" and the entry above it
  were wrong about the cause. A probe of 2026-12-20 on macOS 26.6.2 (25G83) showed that the functions are lost only
  for a page that had not touched `Element` and `Document` before the preference went off, and that a page with a
  script of its own, or one touched by uniterm's script at document start, keeps them and enters at once when the
  preference is back. It is the prototype and not the macOS build.
- 2026-12-20 (work-queue best guess): A failed request counts as the budget's refusal when its report falls inside a
  stretch in which the preference was off for a program, within the 5 s life of that program's activation, and in the
  document the program's input went to. The event names no reason, and a page without activation fails first for that
  reason, so the window is the tab's only way to tell. Nothing at or after the user's next input counts, with no slack,
  since a request that fails there answers the user. WebKit fires two events for one failure, and the tab hears one.
- 2026-12-20 (work-queue best guess): The decision "How does a controller-caused entry meet P15?" is amended, after two
  reviews and the probes of the same day. The old text said only that the preference is off while the program has no
  turn, and that it comes back at the user's next input or when the program has a turn. A page that had touched nothing,
  and a document made while the preference was off, then had no fullscreen functions, so the user's click did nothing
  after a refusal. The amendment adds a page-world script that touches the prototypes, and the preference on for a load
  that replaces the document. A first build turned it on for every load, frames included, and used the activation up
  with one refused request per frame, sent right behind the input. Later presses of the same command gave activation
  again after it, and a program with no turn got fullscreen in a UI test. So the check now runs at the load, after the
  page has handled the input, and the load goes without the functions when the page cannot show that it holds nothing.
  If wrong, the cost is a page with no fullscreen until it is loaded again, not a fullscreen past the bound.
- 2026-12-20 (work-queue best guess): The decision "What does uniterm do when it takes a fullscreen page's view off
  screen, or WebKit leaves it out?" is amended. The old text said "A removal of the web view from the pane ends its
  fullscreen in the same turn". The view is in WebKit's window then, and pulling it out and letting it go crashed the app
  in WebKit, three ways. UTERM-005's entry of 2026-11-08, the user's choice, says no closed view is held, and it stands:
  uniterm drops its reference at the close, and nothing of uniterm's keeps the view. What changes is that the view is no
  longer torn out of WebKit's own window, so it lives there until WebKit's exit ends. "As built" has the times. The
  5 s limit and the choice to leave the view in place are guesses. If wrong, the crash that the user's choice avoids,
  which CI saw on macOS 26.7.2 and the VM's 26.6.2 never showed, could need a process that dies in that time.
- 2026-12-20 (work-queue best guess): A web view WebKit pulled out of its window, as a page dialog does, is put back in
  the pane when the tab is selected, without waiting for the fullscreen state to read not in fullscreen. The state
  stayed at entering through the dialog in the VM, so waiting for it left the card over an empty pane.
- 2026-12-20 (work-queue best guess): The decision "How does a controller-caused entry meet P15?" says now that a load the
  server redirects keeps the preference until that load ends. WebKit asks about a redirect as about a new load, and the
  tab forgot which load held the preference, so only the 10 s limit gave it back. Taking back the page on a dialog is
  also no request to leave, so it starts no 10 s wait.
- 2026-12-20 (work-queue best guess): "What ends a fullscreen when uniterm or the user asks, and the page does not
  answer?" is amended after the row's review. Before, any Esc in the pane's window counted, so one typed in a terminal
  pane beside a page on another Space asked about a healthy page. Any page that had not left was asked about, also one
  that waited in its own dialog after a tab switch. The panel took the keyboard whenever WebKit's window was up, on any
  Space. The decision also said nothing of ADR-05 P4. It says now how the watch on a closed page meets it. Starting the
  10 s over for a page in its dialog, and moving the keyboard as the user changes Spaces, are guesses. If wrong, the cost
  is a question that comes later, or a panel that needs a click first.
- 2026-12-20: Correction of fact, found when the tests ran on macOS 26.7.4 and 27.3. The decision "What ends a fullscreen
  when uniterm or the user asks, and the page does not answer?" said "A tab switch away from a busy page leaves WebKit's
  window over the screen until the bound runs out. The panel then shows over it. "Replace Page" on a tab that is no longer
  selected ends its page, and the tab loads again when the user selects". M2's check said "- A program that fills the
  screen with a busy page and then selects another tab cannot keep the screen. The panel shows after 10 s, and "Replace
  Page" closes WebKit's window". On both builds WebKit's window leaves at the switch. On 26.7.4 the busy page still reads
  fullscreen, so the panel shows after 10 s. On 27.3 the fullscreen ends at the switch, so nothing is asked.
- 2026-12-20: Superseded in part by UTERM-080. The decision "What ends a fullscreen when uniterm or the user asks, and
  the page does not answer?" stands, except that the 10 s bound never offers Replace Page or End Page for a page whose
  process serves another tab's dialog. While WebKit's window is up, the bound dismisses that tab's dialog and waits
  again. While the window is gone, it only waits again. UTERM-080 M4 made the change, since either button would end the
  other tab's page too. Its As built block has the probe behind it.
- 2026-12-20: Correction of fact. Impacts said "M4 depends on M2. When another tab's dialog blocks a fullscreen page's
  content process, it sends `cancelOperation` under this proposal's 10 s bound, or dismisses that dialog if a probe
  shows the exit waits." UTERM-080 M4 sends no `cancelOperation`. Its probe found that the exit waits for the dialog
  on every build, so M4 dismisses the dialog instead, and it changes the 10 s bound as the entry above says.

## References

- `spec/bugs/20261206-page-fullscreen-is-promised-and-never-enabled.md`
- `spec/bugs/20261207-controller-click-opens-pop-ups-with-no-budget.md`, fixed 2026-12-12
- `WKWebView.h` in the macOS SDK, the `fullscreenState` documentation
- UTERM-019: trusted input carries user activation
- UTERM-075: the controller budget
- ADR-14: a controller controls what it opened
