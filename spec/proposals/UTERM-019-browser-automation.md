# UTERM-019: Browser Automation for Controllers

**Status:** implemented
**Created:** 2026-11-11
**Updated:** 2026-11-29

## Dependencies

- UTERM-005 M8, for controller tabs, the browser command schema, and the browser navigation and browser read
  permissions
- UTERM-004 M6, through UTERM-005 M8, for the permission framework the new permissions join
- UTERM-003, for the `uniterm` Janet module and its API version
- UTERM-041 M1, for M3: the marker slot that holds the run-end marker, its kind, and the call that performs its action
- UTERM-042 M2, for M3: "Rebuild Tab" in the tab's right-click menu and the palette, so the run-end marker never ships
  without a way to rebuild its tab

## Impacts

- UTERM-005 — "Control": its line "No command evaluates script in a page" stays true for a controller without browser
  script, and stops being true for one with it. That line is superseded in part once this proposal is accepted.
  Browser read and browser navigation gain a widened meaning, per "Widened browser read and browser navigation".
  UTERM-063 replaces the descriptor's permission versions: a descriptor names each kind alone, and each kind has an
  internal edition. See "Permission descriptor format". Amended 2026-11-27; see Decision Log.
- UTERM-004 — "Permission scopes and approval flow" and "Verified artifact and run binding": three new permission kinds
  join the descriptor's permission set, and so does the pane capture power from UTERM-054. UTERM-063 sets the descriptor
  format to 0, names each permission by kind alone, and gives each kind an internal edition, per "Permission descriptor
  format". Amended 2026-11-28; see Decision Log.
- UTERM-003 — "The API is one Janet module": a second built-in module, `uniterm/browser`, joins `uniterm`, per
  "Helper names". A byte-string value reaches Janet, and the change lands in place while ScriptWire is at 0, after UTERM-063 M2, per
  "Result encoding". Amended 2026-11-27; see Decision Log.
- UTERM-001 — "Commands that wait" and "Result encoding": the applet contract has a pending reply that an applet
  completes later, built by UTERM-007 M5. This proposal adds a byte carrier beside `JSONValue`.
- UTERM-022 — "Commands that wait": the Questions applet's form calls are host calls, so its pending reply lives in
  the host. This proposal's lives in the applet contract. Both follow ADR-11, and neither builds the other's.
- UTERM-004 — "Exec wire format": the command hook it added can reply later, and exec drivers match such replies by
  request ID. Result chunks reach drivers as base64 strings, per "Result encoding".
- UTERM-055 — "The frames' fields" names the exec keys of a read-result chunk, `data` and `offset`, which "Result
  encoding" leaves unnamed. M3 checks them. "How the app bounds browser reads in flight": M3 builds the read hold
  UTERM-055 settles for captures, and UTERM-055 M1 routes capture reads through it.
- UTERM-054 — "Permissions", "Widened browser read and browser navigation", "Commands that wait", "Capability names and
  the unavailable error", "Large results", "Full-page snapshot", and M4. One pane capture power covers every applet, so
  this proposal has no browser capture kind. The viewport and full-page snapshot are UTERM-054's host capture, and
  `:browser/snapshot` is not a capability here. PDF output and find in page stay browser commands under that power.
  Whichever proposal ships first adds the power's name to the descriptor, and the other reuses it. Amended 2026-11-28;
  see Decision Log.
- The follow-up inspector-bridge proposal reuses "Capabilities" and "Page events", and adds private-API capabilities
  to the same set. Its Risks entry ties capability names to `uniterm/api-version`. Under "Capability names and the
  unavailable error" they are append-only instead, and a failure after an effect is that proposal's to define.

## ADR Deviations

- ADR-14 P15, no carve-out: no bound across calls exists for the commands that claim the user's attention. Browser
  input is the most direct case. Each `click`, `scroll`, `press-key`, and `type-text` call moves keyboard focus to the
  controller's tab, so a script that loops one takes the keyboard from the user's pane for the whole run. Opening tabs
  and the other commands that claim attention have the same gap. Every call is bounded in what it targets and how large
  it is, and the user's Revoke and the run's end stop a loop, but P15 says a standing grant is not a bound. No bound
  across calls is built, and none is chosen here, since the shape of one is the user's decision. See
  `spec/bugs/20261129-controller-commands-have-no-bound-across-calls.md`. The deviation does not block this proposal.
  Superseded in part by UTERM-075; see Decision Log.

## Summary

Controller scripts drive their own browser tabs beyond UTERM-005 M8's navigate and read. They run JavaScript, follow
page events, answer page dialogs, capture pages, read and write cookies, and send trusted input. Everything here uses
public WebKit API. A capabilities command tells a script what this build can do.

## Motivation

Chrome exposes the Chrome DevTools Protocol on a debugging port, and tools such as Puppeteer drive pages through it.
WebKit has no such port. The findings note, `spec/reports/20261111-wkwebview-automation-vs-cdp.md`, shows that most of
what that protocol is used for can be built on public WebKit API. UTERM-005 M8 gives a controller navigation and URLs.
That is not enough to log in, fill a form, wait for a page, or check what it shows.

The private-API surface, such as network observation and the debugger, depends on a spike and belongs to the follow-up
inspector-bridge proposal. This proposal holds the work that has no such unknown.

## Design Decisions (Settled)

### Scope of every command

Decision: every command in this proposal acts only on a tab the controller opened, as UTERM-005 "Control" defines it.

- Aimed at any other tab, a command returns the structured error M8 returns.
- A tab a page opens from a controller tab belongs to no controller, as in M8.
- The tab and pane references are the ones UTERM-003 defines. No command addresses a tab by its index, per ADR-02.

Rationale: M8 already protects the user's own tabs this way. The new powers are stronger than navigation, so the
boundary matters more, not less.

### Permissions

Decision: three new typed permissions, separate from M8's browser navigation and browser read and from each other. A
fourth power, pane capture, is UTERM-054's. Amended 2026-11-29; see Decision Log.

- Browser script covers running JavaScript, injecting scripts, answering page dialogs, and the dialog opened and
  script finished events.
- Browser input covers synthesized mouse, key, and scroll events.
- Browser cookies covers reading and writing cookies, per "Cookies".
- Pane capture covers PDF output and find in page in the browser, beside every applet's capture, per UTERM-054. This
  proposal adds no browser capture kind. A snapshot is that proposal's host capture.
- Navigation and frame events fall under browser read, since they carry URLs. User agent, zoom, and print-media
  emulation fall under browser navigation. A controller approved for either before it grew is asked again. See "Widened
  browser read and browser navigation".
- Each permission's approval review states what the build grants, per "Widened browser read and browser navigation".
  Until the milestone that builds a kind's commands, its review says it grants nothing in that build, and the kind holds
  no command power. That milestone moves the kind to edition 1 with its full text, and the kind starts to hold power.
  Browser script then says a script can read and change anything the page shows, signed in as the user. Browser
  cookies says it returns session cookies, including HttpOnly ones. Amended 2026-11-29; see Decision Log.
- An approval stored before these permissions existed cannot cover them, per ADR-09.

Rationale: ADR-09 makes each power its own permission, and says one granted power never silently grants another. A
single automation permission would hand input and cookies to any controller that only needed JavaScript.

### Capabilities

Decision: a capabilities command returns the set of capabilities this build supports, as a record keyed by
capability, per "Capability names and the unavailable error". Amended 2026-11-11; see Decision Log.

- Public-API capabilities always report as available.
- The answer comes from state uniterm computes once at startup. It never waits on WebKit or on a script, per ADR-08.
- A command whose capability is unavailable returns a structured error naming the capability. It never crashes the
  app or the helper.
- The follow-up inspector-bridge proposal adds private-API capabilities to the same set, from its startup probe.

Rationale: a script can check before it relies on something, and a failure that slips past the check still reaches the
caller as an error.

### Page events

Decision: each controller tab keeps a bounded buffer of page events. A script reads it with a cursor.

- The events are navigation started, committed, finished, and failed, plus server redirect, web content process
  terminated, dialog opened, frame appeared, per "Frames", script finished, per "Commands that wait", capture
  finished, and cookies finished, per "Large results". Amended 2026-11-29; see Decision Log.
- A next-events command takes a tab, a cursor, and a timeout. It replies when events past the cursor exist or the
  timeout passes. The reply carries the events, the new cursor, and how many events were dropped since the cursor.
  With no cursor it answers at once with the buffer's newest position and no events, so a reader starts from now. The
  reply also names the event kinds the caller may see. Its dropped count covers only kinds the caller may see. The
  open command answers with the buffer's starting cursor, so a reader can start there and see the load that open
  began. Amended 2026-11-29; see Decision Log.
- A full buffer drops its oldest events and counts them. It never grows past its bound, and never blocks the app.
- The buffer exists only while the tab belongs to the controller. Closing the tab or ending the run discards it.
- Remote callers still receive no pushed applet events. UTERM-004's "Exec wire format" line stands. This is a reply to
  a command.

Rationale: the cursor means nothing is lost between reads, and the dropped count makes overflow visible. It needs no
change to the wire. The inspector-bridge proposal's console and network streams can use the same shape. A push stream
would amend UTERM-004 and the wire protocol, and needs rules for slow handlers and reentrancy. One-shot waits miss
events between waits and stall on a dialog during load.

### Script helpers

Decision: uniterm ships Janet helpers that hide the cursor bookkeeping, built into the helper binary beside the C host
functions.

- They are plain functions, not macros, such as a wait-for that waits on one event type and an each-event that calls a
  handler per event.
- They are part of the `uniterm` module family, in a `uniterm/browser` module, and follow `uniterm/api-version`, per
  "Helper names".
- They are built in because the default sandbox denies loading modules.

Rationale: the raw next-events loop is correct but wordy. Shipping the helpers means every script gets the same
correct handling of cursors and dropped events.

### Page JavaScript

Decision: a run-script command uses WebKit's `callAsyncJavaScript`.

- Arguments pass as typed values, never by building source text.
- The command replies at once with a handle. The promise's value or its error is read under that handle, per
  "Commands that wait". Amended 2026-11-11; see Decision Log.
- It can target a frame of the tab, per "Frames".
- The reply is page-controlled data. uniterm validates its size and shape like any other script input.
- A script injection command adds a script at document start or end, in the main frame or all frames, for the tab's
  later loads.

Rationale: typed arguments rule out injection through string building. Awaiting promises matches how pages work.

### Dialogs in controller tabs

Decision: a script with browser script answers alert, confirm, and prompt dialogs in its tabs.

- A dialog opening appears as a page event. An answer-dialog command accepts, dismisses, or supplies prompt text. A
  dialog the browser dismissed at once, over the held limit or after the user stopped the page's dialogs, carries
  `answered`, and answering it is an error. The dialog's card says a controller drives the tab, when the tab's run
  holds browser script. Amended 2026-11-29; see Decision Log.
- Waiting for the answer never blocks the main thread, per ADR-08. WebKit's completion handler is held, as
  `PageDialog` already holds it.
- A tab that is not selected holds back the user's view of its dialogs until it is selected. The script may still
  answer them, per "An unanswered dialog". Amended 2026-11-27; see Decision Log.

Rationale: a page that calls `confirm()` stops until it gets an answer. Without this, a script cannot get past it.

### Cookies

Decision: a script with browser cookies reads and writes cookies only for the origins currently loaded in its tabs.

- It uses `WKHTTPCookieStore`, so HttpOnly cookies are included.
- A cookie for any other origin is refused with a structured error.

Rationale: the browser has one persistent website data store, per UTERM-005 "Website data". Access to the whole store
would hand a controller session cookies for sites it never opened. A controller can already reach an origin's cookies
by navigating there, which browser navigation allows.

### Trusted input

Decision: synthesized input behaves as the user's input does. Amended 2026-11-21; see Decision Log.

- A synthesized click moves focus as the user's click does. Keys go to that tab.
- A key press sent to one of the controller's tabs that does not hold focus first focuses that tab, as the user's
  click would, and then goes to it. The user can type only into a focused tab, and a controller's keys follow the same
  path. Amended 2026-11-21; see Decision Log.
- uniterm builds AppKit events and delivers them to that tab's web view directly.
- Synthesized keys go only to the web view. They never reach window keys or the app menu, per ADR-04. A menu command
  acts on the focused pane, outside the controller's tabs. This is ADR-15's carve-out for authority: ADR-14 confines a
  controller to what it opened, and a window key would reach past that.
- Trusted input carries user activation. A page can then open pop-ups, write the clipboard, enter fullscreen, and play
  sound, as if the user had clicked. Browser input's review text says so. Amended 2026-11-11; see Decision Log.

Rationale: a program's input is the same operation as the user's, and it behaves the same way, per the retraction of
ADR-12 and UTERM-037. A click that moves focus is what the user's click does. Events from page JavaScript are
untrusted, and pages refuse them for pop-ups, clipboard writes, and many form controls. Events WebKit receives through
AppKit count as real input.

### What is never restored

Decision: injected scripts, the user agent, zoom, and print-media settings that a controller sets are never saved in
the layout. A relaunch or an undo never re-runs a controller's scripts, per ADR-03.

### Frames

Original question:

How a script names a frame for run-script and injection.

- A frame ID uniterm assigns and reports in page events.
- A selector path, such as an iframe's name or URL. It is readable, but not unique.
- Main frame only in this proposal, with frames added later.

Decision: a frame ID that uniterm assigns to each frame's document. Run-script checks at use that the frame still
holds that document. Main frame only is the fallback if WebKit cannot target a held frame. (autonomous)

- A document-start script in the controller world runs in every frame of a tab a controller owns, and reports in.
  uniterm keeps the `WKFrameInfo` that WebKit attaches to the message, never a value the page supplies. A tab the user
  browses never gets it. A tab gets it when a controller first owns it, so a document already on screen at that
  moment is not announced until it loads again. Amended 2026-11-29; see Decision Log.
- The same script makes a random token for its document and keeps it in the controller world, where page script
  cannot read or change it. The report carries the token, and uniterm records it with the ID. Controller code can
  post a report too, but WebKit attributes it to the frame it came from, so it can change only that frame's own token.
  Each reporter also keeps a secret in its own closure, which no other frame can read. A report that retires a frame
  or links a child must carry it. Controller code in a same-origin frame can read another frame's token, and the
  secret stops it from retiring that frame or speaking for it. Amended 2026-11-29; see Decision Log.
- An ID names one document in one frame. A new document in the same iframe gets a new ID. For a controller-world run,
  the old ID is stale.
- A subframe's reporter also posts a link nonce, which is not its token, to its parent window. The parent's reporter
  takes a nonce only from a message whose source is one of the parent's own direct child windows, and reports it under
  its own token. uniterm joins the two reports. A child may send its parent at most eight nonces. A page can read a
  nonce, but it cannot make another frame take it, and one child cannot fill the parent's room for the others. A
  hostile child can still announce itself under its true parent. That names only itself. A subframe whose parent never
  reports is never announced.
- A frame leaves the list when its document goes. A document restored from the back-forward cache never reruns the
  script, so its reporter announces it again on `pageshow`, under a new ID, with the same token. The main frame is
  announced too, with no parent. Amended 2026-11-29; see Decision Log.
- A frame-appeared event carries the ID, the frame's origin, and its parent's ID. A list-frames command returns the
  tab's live frames. Both need browser read or browser script, since a script cannot target a frame it
  cannot name.
- A controller-world run-script with a frame ID checks, inside the same call and before its body runs, that the frame
  still holds the token recorded for the ID. A same-origin navigation inside the frame fails the check.
- A page-world run-script with a frame ID checks, inside the same call, only that the frame still holds the recorded
  origin. An opaque origin never matches. Its arguments are visible to every page script of that origin anyway, so a
  same-origin replacement document learns nothing more.
- A failed check or a gone frame returns a structured error. A controller-world run never runs in another document,
  and no run falls back to the main frame. Amended 2026-11-11; see Decision Log.
- Injection does not take a frame ID. `WKUserScript` targets the main frame or all frames, as "Page JavaScript" says.
- M3's first check proves that a held `WKFrameInfo` still targets its frame, including a cross-origin frame. If it
  does not, run-script targets the main frame only, and frames reopen as a design question.

Rationale: the public `WKFrameInfo` header says the object does not identify a frame across delegate calls, so
uniterm must name frames itself. The ID is per document, and the check runs at use. Together they keep a
controller-world script's arguments, such as a password, from reaching a document that replaced the one the script
chose. A page-world run keeps them from reaching another origin. A selector
path is page-controlled and not unique. Main frame only leaves cross-origin iframe flows undone, such as embedded
logins and payment fields. Converged in 1 pass.

### Widened browser read and browser navigation

Original question:

"Permissions" puts page events and find in page under browser read, and user agent, zoom, and print-media emulation
under browser navigation. UTERM-005 defines browser read as URLs and titles, and browser navigation as open, navigate,
reload, back, forward, and select. ADR-09 says a change in permission meaning cannot increase an existing approval. An
approval stored under M8's meaning must not cover the new commands. Raised by the review's ADR check.

Decision: browser read and browser navigation each grow. A controller approved before they grew is asked again
before it can use the new parts. An approval made before covers only UTERM-005 M8's commands. Find in page moves to the
pane capture power. Dialog and script events go under browser script. Amended 2026-11-28; see Decision Log.

**Decided by:** user, 2026-11-27

- Browser read still covers URLs and titles. It also covers these page events: navigation started, committed, finished,
  and failed, server redirect, content process terminated, and frame appeared. Browser script also unlocks frame
  appeared and list-frames, per "Frames".
- Browser navigation also covers user agent, zoom, and print-media emulation.
- The pane capture power covers find in page and PDF output, beside every applet's capture, per UTERM-054.
- Browser script covers the dialog opened and script finished events, per "Commands that wait".
- Each permission means what the running build says it means, per "Permission descriptor format".
- Each build's review text describes only what that build grants.

Rationale: ADR-09 says a change in meaning cannot increase an existing approval. UTERM-063 gives each permission kind an
internal edition that uniterm records with each approval. When a kind grows, its edition moves, and an older approval
stops covering it. That works in either build order. Find returns a match
result, so repeated queries recover any text on the page. That is page content, not an address, and capture already
reveals it. A dialog's message is page text too, so its event cannot ride under browser read. Amending UTERM-005 first
would bet on M8 starting after this proposal is accepted, when M1 starts after M8. New permission kinds for events and
settings would add review entries with no power behind them that the grown meanings lack. Converged in 2 passes.

### Commands that wait

Original question:

How a command replies when its answer comes later. Next-events waits up to a timeout, and run-script awaits a promise.
An applet's `perform` returns its reply synchronously today, and the dispatcher delivers commands one at a time on the
main thread. On the script side, a `uniterm` call blocks the Janet VM until its reply arrives. A page that calls
`confirm()` from a run-script stops the promise, and the same script cannot answer the dialog while it waits. Raised by
the review.

Decision: next-events is the only applet command that waits, through a deferred reply in the applet contract. Every
command whose WebKit call finishes later returns a handle at once, and its result is read under that handle.
(autonomous) Amended 2026-11-28; see Decision Log.

- UTERM-054's capture holds its reply until the PNG is ready, under ADR-11, and returns a result handle. It is a second
  wait. It is a host ScriptWire call and not an applet command, so it has no `mayWait` marker and takes no slot in the
  applet contract's pending replies.
- The applet contract has a pending reply that the applet completes later. UTERM-007 M5 built it for the text viewer's
  wait command, and this proposal's M2 reuses it for next-events. A schema entry marks a command that may wait with
  `mayWait`, and dispatch fails a pending reply from any other command. Before a pending reply completes, the
  dispatcher checks the caller's authority again. Revocation, a control change on the pane, run end, and pane close
  fail it. The dispatcher caps pending replies at 64 per window and 16 for one grant, so no caller fills the window's
  room. Amended 2026-11-29; see Decision Log.
- Run-script replies at once with a handle. The result goes into a slot for that handle, outside the event buffer, so
  no burst of events can push it out. A script finished event naming the handle enters the buffer. A read-result
  command returns the value or the page's error, in chunks per "Large results". Each tab caps its outstanding runs.
- PDF output, find in page, and cookie reads and writes follow the same pattern, per "Large results".
- A dialog that opens while a script runs is the next event the script sees. The script answers it, and the promise
  can then settle.
- Each event kind is gated by the permission whose power it reveals, per "Widened browser read and browser
  navigation". Next-events needs at least one permission that gates an event kind, and returns only the kinds the
  caller holds. Events the caller cannot see neither count as dropped nor end its wait.

Rationale: an applet's `perform` replies synchronously today, and a `uniterm` call blocks the Janet VM until its reply.
A run-script that waited on its promise would deadlock on a page `confirm()`, since the script could not answer the
dialog. An early error would say nothing ran when the script had already run, which breaks the contract that an error
leaves the applet unchanged. Deferring only a read means a failed pending reply never hides an effect. A result kept
outside the ring cannot be evicted, and a side-effecting script cannot be safely run again. Polling with a sleep
would not resume in the REPL, which does not run Janet's event loop. Converged in 2 passes.

### Capability names and the unavailable error

Original question:

The symbols the capabilities command returns, and the error kind for an unavailable capability.

- Reuse the existing `unsupported` kind, with the capability named in the message.
- Add a new `unavailable` kind, so a script can tell "this build cannot" from "this applet has no such command".

Decision: the capabilities command replies with a record keyed by capability. Names are append-only. An unavailable
capability returns a new applet code, `unsupported-capability`, carried on the existing wire kind `unsupported`.
(autonomous, judge)

- The reply is `{:available {:browser/run-script true ...}}`. Only record keys reach Janet as keywords, so a list of
  symbols would arrive as strings and fail every membership test.
- Names are namespaced by applet type and named for a feature, never for a permission. This proposal's names are
  `:browser/events`, `:browser/run-script`, `:browser/inject-script`, `:browser/frames`, `:browser/dialogs`,
  `:browser/pdf`, `:browser/find`, `:browser/page-settings`, `:browser/cookie-store`,
  `:browser/pointer-input`, and `:browser/key-input`.
- A name never changes meaning. A dropped feature leaves the set. A rename adds one name and drops the other. None of
  this bumps the browser command schema, which stays at 0.0. Together with UTERM-020, the set stays within 64 names, the
  most fields a script record holds. The set has no snapshot name, since UTERM-054's host capture takes both the
  viewport and the full page. Amended 2026-11-28; see Decision Log.
- `unsupported-capability` comes back only for a capability missing from the set, and only when nothing ran. A listed
  capability that cannot run now returns `failed`, which also means nothing ran. A failure after an effect is
  UTERM-020's to define.
- The message names the capability. Janet sees `:unsupported`, as it does for a wrong applet type or schema version.
  The script already knows which type and version it sent.
- Any caller that may command the pane may call the capabilities command. It needs no browser permission. It names the
  pane, not a tab, since a script asks before it opens one. Amended 2026-11-29; see Decision Log.
- Skew: the browser schema is at 0.0, per UTERM-063, so new commands and new reply keys land in place with no bump. An
  older script's message is read with its old meaning or refused by name, never reinterpreted. A script on a build
  without this proposal gets `:bad-argument` from the capabilities command, and nothing runs. The shipped helpers read
  that as an empty set. After uniterm's maintainers declare the schema stable at 1.0, new commands and new reply keys
  bump the minor, never the major, per UTERM-007 M5. Amended 2026-11-27; see Decision Log.

Rationale: an unknown command already maps to `:bad-argument`, so the open question's premise, that a script cannot tell
"this build cannot" from "no such command", does not hold. A new wire kind would buy a distinction no current caller
needs, at the cost of a change to ScriptWire. A rename that changed a schema's major version would break every browser
script, including scripts that never check capabilities. UTERM-020 can fail a capability the startup set lists, so the
error kind follows membership in the set. Judge after 3 passes, on budget. The critic moved from bare error reuse, to a
symbol set with schema bumps, to this record. Each move rested on code facts the judge re-checked.

### Permission descriptor format

Original question:

How the four permissions enter the controller descriptor. UTERM-004's format 1 knows only `pane-control` and
`capability`. Candidates: new kinds in a format 2, coordinated with how UTERM-004 M6 and UTERM-005 M8 add browser
navigation and browser read, or browser permissions as one kind with typed scopes.

Decision: a descriptor lists each permission by name, with no version number. uniterm records with each approval what
the permission allowed at the time, as an internal edition. When a permission grows, an older approval stops covering
it, and the user is asked again. Amended 2026-11-28; see Decision Log.

**Decided by:** user, 2026-11-27

- The descriptor format is 0, per UTERM-063. This proposal adds browser script, browser input, and browser cookies as
  new permission names, and grows browser navigation and browser read. UTERM-054 adds the pane capture power, which
  this proposal's PDF output and find in page use.
- An unknown permission name refuses the whole descriptor at load. So does a permission that names a version. The same
  name listed twice is refused.
- Approvals record each permission's name, edition, and scopes. A request at the approved edition needs no new review.
  A grown permission needs one.
- Each command is gated on its own permission alone. Browser read covers the page events this proposal adds. An approval
  made before that does not cover them, and the user is asked again.
- Skew: the descriptor format is 0 and does not bump. A build that lacks a permission name refuses the descriptor at
  load, by name. A newer app asks again for a permission that grew since the approval. An older app reading a newer
  policy file grants nothing from an entry it cannot read, keeps that entry byte for byte, and counts it. Every other
  approval keeps working, per UTERM-004 and UTERM-067. No deploy order is needed.
- Skew for exec drivers: a deferred reply reaches a driver matched by request ID, as layout replies already do. An old
  driver never sends the new commands. A new driver on an old app gets `unknown-command`, and nothing runs. The
  `unsupported-capability` code reaches a driver as a new code string. A driver that does not know it treats it as a
  refusal, and nothing ran.

Rationale: approvals must key on meaning, not on file layout. A new format per meaning change would make a signed
update that only changes the format ask again for nothing, or else let a changed meaning slip past ADR-09. A version
written by the author would be the same constant in every descriptor. uniterm keeps the edition itself, so a grown
permission is asked again and nothing else is. UTERM-020 adds six more kinds, and each is a new name with no format
change. Converged in 1 pass.

### Content world

Original question:

Where run-script and injected scripts run by default.

- An isolated world. The page cannot see or tamper with the controller's code, but the script cannot read page
  JavaScript state.
- The page's own world. The script sees everything the page's scripts see, and the page can interfere with it.
- The caller names the world on each call, with one of the two as the default.

Decision: run-script and injected scripts run in an isolated controller world by default. A call may choose the page
world instead. (autonomous)

- The choice has exactly two values, isolated or page. A script cannot name a world, so it can never reach uniterm's
  own worlds, such as the unsent-input tracker's. The frame reporter runs in the controller world, per "Frames".
- The page world needs a copier that a document-start script defines, so it is whole only on a document that loaded
  after the controller owned the tab. On a document that loaded before, a page-world call can return a string, number,
  boolean, null, or undefined. Any other result is refused, with a message that names the primitive, the isolated
  world, and a reload as the ways out. The call reads nothing a page can replace. Amended 2026-11-29; see Decision
  Log.
- One isolated world serves every controller. A tab belongs to one controller for one live grant, so no two runs
  script the same document.

Rationale: in the page world, the page can wrap, detect, and fake the controller's code, so no result could be trusted
more than the page. Some tasks need page JavaScript state, such as a framework's store, so the page world stays
available on request. Denying the page world would not make a boundary, since the shared DOM lets a script insert a
`<script>` element. Converged in 1 pass.

### Buffer size and event contents

Original question:

How many events a tab's buffer keeps, and how much of a URL an event carries. A full URL may carry tokens, which is
why browser read covers events.

Decision: each tab's buffer is bounded by event count and by bytes, and every event fits one reply. A tab keeps 256
events and 128 KiB, a run 512 KiB across its tabs, and a reply carries at most 64 events and 40 KiB. A URL is cut at
2048 bytes, a dialog message at 1024, a frame origin at 256, and a failure message at 256. A call waits at most 30
seconds, and 10 seconds when it names no time. Bytes count an event's field text at its worst encoded size, with a
fixed overhead, so a reply's budget holds for escaped text. A cut falls on a character boundary. (autonomous)
Amended 2026-11-29; see Decision Log.

- An encoded event always fits one script reply, which holds 63 KiB, with room to spare. A URL over its field cap is
  cut to a prefix and carries a truncated flag. A dialog message has its own cap and flag.
- A reply carries as many events as fit, and the rest wait for the next read. The cursor always moves forward.
- The buffer stores only the event kinds the run's permissions cover. Hidden kinds never take its bytes. Only a power
  that stands for the whole run counts. A power the user allowed once for one command starts no record. Amended
  2026-11-29; see Decision Log.
- A byte budget per run sits above the per-tab budgets.

Rationale: an event too large for one reply would stop the cursor for good, or would be dropped without a count.
Either breaks the settled promise that nothing is lost between reads. A count bound alone does not bound memory.
Stripping query strings hides nothing, since browser read returns full URLs, and it breaks waits on OAuth callbacks.
Converged in 1 pass.

### Large results

Original question:

How a result larger than one message reaches the script. ScriptWire caps every message body at 64 KiB, and an exec
frame at 1 MiB. A viewport snapshot or a PDF is usually larger. Raised by the review.

Decision: chunked reads under a handle. Every command whose WebKit call finishes later replies at once with a handle,
as run-script does. (autonomous) Amended 2026-11-28; see Decision Log.

- PDF output, find in page, cookie reads, and cookie writes each reply with a handle. WebKit reports each of them
  through a completion handler. A snapshot is UTERM-054's host capture, with its own held reply and result handle, and
  is not read here.
- A completion event names the handle and carries the result's byte size. Each command's permission gates its event.
  Next-events needs at least one permission that gates an event kind.
- A read-result command takes a handle and an offset, and returns a chunk. A chunk's encoding fits one reply.
- Retained bytes are capped per result and per run. A result over its cap is refused with a structured error.
- A slot is freed on discard, at run end, and on revocation. A completed read does not free it, so a script can retry a
  chunk.

Rationale: a 63 KiB reply cannot carry a snapshot or a PDF. Writing results to disk would need the unscoped `fs-read`
capability and would leave page images behind after a crash. UTERM-020 rules out such files. Writing to a path the
script names would let the app write where the helper's sandbox refuses. Raising the message cap still fails for a
large PDF, and encoding tens of MiB on the main thread works against ADR-08. Chunked reads work on any transport and
match UTERM-020's body chunks. Converged in 1 pass.

### An unanswered dialog

Original question:

What happens when a script does not answer a dialog.

- A timeout, then dismiss.
- A timeout, then show the dialog to the user in the pane.
- Show it to the user at once, and let the script answer first if it can.

Decision: a dialog in a controller tab shows to the user as it does today, and a script with browser script may answer
first. The first answer wins. A dialog in a controller tab takes focus as any tab's dialog does. (autonomous)
Amended 2026-11-27; see Decision Log.

- The dialog appears when its tab is selected, as today. When the script answers first, the
  user's view of it closes. When the user answers first, answer-dialog on it returns a structured error.
- A dialog in a controller tab takes the first responder exactly as any tab's dialog does. The in-pane dialog takes it
  when the pane held focus. A controller tab has no exception.
- A tab that is not selected holds back only the user's view. A script may answer a dialog there, so a controller's
  own `confirm()` never stalls its run. Amends "Dialogs in controller tabs".
- At run end or revocation, an unanswered dialog simply stays with the user.

Rationale: holding a dialog for the script would leave the user looking at a frozen page with no dialog and no
explanation. Dismissing after a timeout would cancel a confirm or a prompt that nobody chose to cancel. A hold until
run end freezes the page for a run that never handles dialogs. Showing the dialog at once needs no timer, and
revocation needs nothing new. Converged in 1 pass.

### Injection lifetime

Original question:

How long an injected script lasts: until removed, until the next top-level navigation, or for the run.

Decision: an injected script lasts until the script removes it, the run ends, or the grant is revoked, whichever comes
first. One owner per tab keeps the tab's user-script list. (autonomous)

- Injection returns an ID, and a remove command names it. Each tab caps its injections.
- One per-tab owner holds the user-script list. It rebuilds the list in a fixed order: uniterm's media-capture,
  unsent-input, and frame-reporting scripts first, then the controller's injections. The frame-reporting script is in
  the list once a controller owns the tab. Every removal goes through it, since WebKit offers only removal of every
  script at once. Amended 2026-11-29; see Decision Log.
- A web view rebuilt after a content process loss or a hang reinstalls the controller's injections while the run is
  live. After the run ends, a rebuild never reinstalls them. The content process terminated event tells the script a
  rebuild happened.
- Removal applies to loads that start after its reply.

Rationale: ADR-09 ends authority at run end and on revocation, so no injection outlives them. Multi-load flows, such
as redirect chains and sign-in callbacks, need an injection to span loads. A script must be able to take back an
injection it no longer wants without ending its run. Today the unsent-input tracker's removal wipes the media-capture
script too, since no one owns the list. A single owner fixes that, and the M3 checks that removal leaves other scripts
in place depend on it. Converged in 1 pass.

### What a run leaves in its tabs

Original question:

A run-script can add a listener or a timer to a controller tab's document, in either content world. When the run ends
or its grant is revoked, the tab passes to the user, and its remote-control marker goes away. The listener keeps running
until the document unloads. It could read what the user types and send it out with `fetch`. ADR-09 says revocation
prevents new authorized effects. Reloading the document ends the code, but loses unsent input, which UTERM-005 "Unsent
input" guards on close and hang recovery. Raised by the review.

Decision: at run end or revocation, uniterm rebuilds every tab whose documents the run scripted, per "Reach of the
run-end cleanup". Amended 2026-11-11; see Decision Log. The one exception is a document
holding unsent input, whether the user or the controller typed it. Such a tab keeps a marker until its scripted history
entry is gone. Amended 2026-11-21; see Decision Log. A post-result page is spared the same way, whoever caused the
post. Amended 2026-11-21; see Decision Log. (autonomous)

- A document counts as scripted when run-script touched it, or when it loaded while one of the run's injections was
  active. A tab that a scripted document opened during the run counts too.
- The run's injections are removed before any rebuild, so the fresh document runs none of them.
- Unsent input counts the same from either source. The unsent-input tracker sees a field a controller's trusted input
  filled as it sees the user's typing. A tab holding either is spared.
- uniterm does not tell the user's input from the controller's. A form the controller fills and submits leaves a
  result page that counts as if the user had done it, per ADR-15.
- A rebuild never resends a form and never asks. A post-result page is spared, whoever caused the post, per "Reach of
  the run-end cleanup".
- A tab that is not rebuilt shows a marker saying a controller's code may still run in it. The tab's right-click menu
  offers a rebuild under the marker's meaning, and so does the palette, per UTERM-042. A click on the marker itself
  does nothing. The rebuild goes through the existing unsent-input question. Amended 2026-11-21; see Decision Log. The marker follows the scripted history entry. A same-document
  navigation does not clear it, and going back to a cached scripted page shows it again.

Rationale: a listener a run-script adds keeps running after the tab passes to the user. It can read what the user
types and send it out, which breaks ADR-09's promise that revocation prevents new authorized effects. A reload ends
it. Rebuilding over unsent text would discard it, and the text is the same whoever typed it. The user's own
reload never reads unsent input. The
question in UTERM-005 "Unsent input" guards close, quit, and hang recovery, and a rebuild is a close of the old web
view. Sparing every tab with unsent input leaves the common automation path unrebuilt, since a controller's trusted
input fills forms too. The same holds for a post-result page the controller submitted. The user accepted that cost:
fewer tabs are rebuilt at run end, and they keep a marker instead. Closing tabs loses the page the automation produced. Disclosure alone leaves the code running
where a reload is safe. Converged in 1 pass. Amended 2026-11-21; see Decision Log.

### Full-page snapshot

Original question:

Whether a snapshot can cover the whole page. Candidates: `takeSnapshot` with a large rect, scroll-and-stitch, or PDF
only.

Decision: a full-page snapshot rasterizes `createPDF` output of a rect covering the content size. UTERM-054 M2 built
and proved it on macOS 26. `takeSnapshot` with a rect past the viewport leaves the off-screen part blank, so it serves
the viewport only. (autonomous) Amended 2026-11-28; see Decision Log.

- The route is UTERM-054's. Its host capture takes the full page for the user, scripts, and controllers. UTERM-054 M2
  builds the route and its clamp, since this proposal's M4 builds no snapshot command.
- The content size is read in a content world of the capture's own, `uniterm.capture`. It is not the page's world, and
  it is not the controller world, since a capture holds no run-script power.
- A page that scrolls an inner container gets its viewport, and lazy content off-screen shows as placeholders. The
  command's documentation says so.
- Pixel area is clamped before rendering, so a page cannot force a huge bitmap past the per-result byte cap.
- Scroll-and-stitch is not used. It changes the page under the pane capture power and needs the input power.

Rationale: the PDF route produces a full-page image without moving the page, and it draws fixed, transformed, and
canvas layers where the page puts them. Scroll-and-stitch fires scroll events, triggers lazy loading, and repeats
sticky headers. `takeSnapshot` gives image callers only the viewport. Converged in 1 pass.

### Helper names

Original question:

Which helpers ship, and whether they live in `uniterm` or a separate built-in module such as `uniterm/browser`.

Decision: a built-in module, `uniterm/browser`, that follows `uniterm/api-version`. Its helpers read through an
explicit reader value the script holds. (autonomous)

- `(browser/events pane tab)` returns a reader. It records the buffer's head cursor when it is made, so a script makes
  it before it navigates or runs a script, and no event between the action and the first read is missed. A tab that
  open has just made has begun loading, so `:cursor` starts the reader at the cursor open answered with. The reader
  takes no version argument and carries none. A changed event shape takes a new event name. The old name is retired and
  refused by name, so an old script never gets a new shape under an old name.
- `wait-for` takes a reader, an event kind, and a deadline. `each-event` takes a reader, a handler, and a stop rule.
  `await-result` takes a reader, a handle, and a deadline. It waits for the handle's completion event, reads every
  chunk, and returns the whole value. `await-bytes` does the same for a PDF and returns its bytes with no parsing,
  and `await-find` for a find. `await-cookies` does it for a cookie read or write. `pdf`, `find-text`,
  `page-settings`, `get-cookies`, and `set-cookie` send their commands. `capabilities` returns the available set, and
  reads `:bad-argument` as empty. Amended 2026-11-29; see Decision Log.
- Events a helper passes over stay queued in the reader. No helper consumes another's events.
- A dialog opened during any wait goes to an `:on-dialog` handler. With no handler, the helper raises a structured
  error carrying the dialog. A dialog is never skipped.
- Every wait has a deadline, and loops next-events under its maximum timeout. A deadline is milliseconds. `wait-for`
  takes the kind as a string, since an event's kind reaches Janet as one. A failure is a struct of `:kind` and
  `:message`, with `:timeout`, `:dropped`, `:dialog`, `:hidden-kind`, `:unsupported`, `:capture`, or `:cookies` as the
  kind. `each-event` stops when its handler returns `:stop`, after the kind named by `:stop-on`, or at its deadline, and
  returns `:stopped` or `:deadline`. Amended 2026-11-29; see Decision Log.
- Dropped events are always reported the same way: the helper raises a structured error that carries the dropped
  count, unless the caller passed an `:on-drop` handler. `await-result` checks the result's slot after any drop, since
  the slot outlives the event.
- `await-result` discards its handle on every exit path.
- The helpers use no `ev/` calls, since the REPL does not run Janet's event loop.

Rationale: helpers that skip a dialog would stall on the exact `confirm()` that "Commands that wait" was settled to
handle. A start point taken when the helper is called misses a load that finishes before the first read. A start
point at the oldest event returns an earlier load's events. A hidden cursor shared per tab would let one helper eat
another's events, and would be hidden state the script cannot see. The schema is frozen at 0.0, so a
version carried by the helpers could refuse nothing. Retiring and refusing the old event name by name keeps an old
script from reading a changed shape. A
separate module keeps UTERM-020's console and network helpers, and later applets' helpers, out of `uniterm`. A second
version number would guard no skew, since the helpers and the C functions ship in one binary. Blocking wrappers for
each handle command would hide the handle, and an interrupted wrapper would leave a slot nobody can free. Converged
in 1 pass. Amended 2026-11-27; see Decision Log.

### Reach of the run-end cleanup

Original question:

"What a run leaves in its tabs" reloads scripted documents, but three cases escape it. A page that came from a form
post is exempt, even when the controller submitted the form. A scripted document the tab navigated away from can come
back from the back-forward cache with its listeners alive. A page-world run-script can register a service worker,
which survives a reload and runs on the user's later visits. Raised by the coherence review.

Decision: at run end or revocation, each scripted tab is rebuilt instead of reloaded. A post-result page is spared from
the rebuild, whoever caused the post. Amended 2026-11-21; see Decision Log. Service worker registrations that are new
since the run started, for scripted sites, are removed. (autonomous, addition)

The rebuild is uniterm's own work when a run's permission ends. ADR-15 says such work is not the program's operation,
so it follows its own rules rather than a user action's: it never resends a form and answers its questions no. It
still treats what the program left the way it treats what the user left, as ADR-15 asks. Unsent input and a
post-result page count the same from either source.

- A rebuild drops the web view and builds a fresh one that restores the tab's history and loads the current entry
  anew, as recovery from a content process loss already does. Every live and cached document the run scripted is
  gone, and no form is resent.
- A post-result page is spared from the rebuild, whoever caused the post. A form the controller filled and
  submitted counts as if the user had done it. A spared page keeps its marker until its scripted history entry is
  gone, as a tab spared for unsent input does. Nothing attributes input, so nothing can fail to.
- The user accepted the cost. More tabs keep a page the controller scripted, behind the marker, instead of being
  rebuilt. The page's code can run until the user chooses the tab's "Rebuild Tab" or the history entry goes.
- At run start uniterm records which scripted-site data records already hold a service worker registration. At run
  end it removes registrations from sites that had none. A record covers a whole site, so a registration added on
  one host of a site that already had one survives. A registration the user's own tab added during the run is
  removed too. Changes to other site storage stay, as an accepted risk. The scripted sites are the host of every
  document a scripted tab loads during the run. The end reads the store once and removes exactly the records it read,
  under a five second bound. A removal that has not finished by then, as one cannot at quit, is logged as not done.
  Amended 2026-11-29; see Decision Log.
- The rebuild waits only for an open dialog, since a dialog stops page JavaScript. While it waits, the tab shows the
  marker. Other open questions, such as a download, an external app, or a resend, are answered no by the rebuild, as
  recovery from a content process loss already does.
- This replaces the reload in "What a run leaves in its tabs". Amended 2026-11-11; see Decision Log.

Rationale: a reload leaves the back-forward cache in place, so a scripted page can come back with its listeners alive.
A fresh web view has no cache. Reloading a post result raises the resend refusal and leaves the scripted document
running. Telling who caused a post cannot work, since uniterm cannot see which content world started a navigation.
It no longer matters. Under ADR-15 the controller's submit is the user's submit, and the page is spared either way.
Removing every
registration on a scripted site would delete the user's own workers and push subscriptions. Converged in 1 pass.

### Who builds the permission descriptor rules

Original question:

"Permission descriptor format" says UTERM-005 M8 adds its two kinds to the descriptor. UTERM-005 is accepted, and its M8
says nothing about how the descriptor names a kind. M8 starts before this proposal's M1, which also adds kinds. The
descriptor refuses any kind it does not know, so M8 must change it somehow. Raised by the coherence review.

Decision: the descriptor's rules live in their owner, UTERM-004 "Verified artifact and run binding". UTERM-063 sets the
format to 0 and has each permission named by kind alone. UTERM-005 M8 adds browser navigation and browser read by name.
This proposal's M1 adds the three new names. (addition) Amended 2026-11-29; see Decision Log.

- UTERM-004 holds the name table, the refusal rules, and the edition each approval records. UTERM-063 M1 built them.
- UTERM-005 M8 adds browser navigation and browser read to the table by name. Its checks require that a descriptor
  naming only those two kinds loads.
- This proposal's M1 adds browser script, browser input, and browser cookies by name. It also adds the pane capture
  power by name, as `pane-capture`, unless UTERM-054 M5 has added it first. Whichever ships first owns the code, and the
  other reuses it. M2 moves the edition of browser read when it adds events and frames. M4 moves the edition of browser
  navigation when it adds page settings. UTERM-054 M5 moves the edition of pane capture when it builds capture, and M4
  moves it again when it adds PDF output and find in page.

Rationale: M8 must change the descriptor, since it refuses any kind it does not know. Pointing accepted M8 at this
draft's text would let shipped builds read a descriptor no accepted document defines. Writing the rules into UTERM-004,
which owns the descriptor, gives M8 an accepted definition. Moving M8 after M1 would form a cycle, since M1 tests M8's
kinds. A separate proposal for a few rules would delay M8 for its own review. Converged in 1 pass.

### Result encoding

Original question:

What a read-result chunk holds, and how a script turns chunks into a value. A script value's string holds at most 4096
bytes, a record at most 64 fields with short ASCII keys, and nothing nests past 8 levels. There is no byte type. A PNG
or a PDF is binary, and a JavaScript object can have any keys. Raised by the coherence review.

Decision: every chunk is bytes, carried by a new byte type, and a JavaScript result is serialized in the caller's own
text form. Janet callers get Janet data notation, and exec drivers get JSON. (autonomous)

- An applet reply gains a byte carrier separate from `JSONValue`, which is also the stored form of applet
  descriptions. ScriptValue gains a byte-string type that reaches Janet as an immutable string. The exec wire carries
  the same bytes as a base64 string.
- Every chunk rides the byte type, text and binary alike. A chunk taken at a byte offset can split a UTF-8 sequence,
  which a ScriptValue string would cut or refuse.
- Images and PDFs are their raw bytes.
- `await-result` joins a Janet caller's chunks and reads the text with a parser that requires exactly one complete
  form. It never calls `eval` or `unmarshal`. It uses the parser object and checks the parser's state, since core
  `parse` returns the first form of a longer text. Amended 2026-11-29; see Decision Log.
- The mapping from a JavaScript value is fixed. Object keys are always strings. JS `null` is `:null` in Janet and
  `null` in JSON, since a Janet struct drops a nil value. NaN and the infinities are the strings `"NaN"`,
  `"Infinity"`, and `"-Infinity"`. A Date is an ISO 8601 string in UTC. `undefined` is `null`, and an object field
  that holds `undefined`, a function, or a symbol is left out. A lone surrogate is U+FFFD. A function, a symbol, a
  big integer, a DOM node, and an object that contains itself are refused. Janet's reader drops the sign of a negative
  zero. Amended 2026-11-29; see Decision Log.
- The app's serializer enforces the bounds that ScriptValue's limits enforced before: the per-result byte cap, and a
  nesting cap that is the same for both forms. A result past either is refused with a structured error.
- A handle reads in the form of the caller kind that made it. The byte size, the cap, and the offsets count that form.
- Skew: ScriptWire is at 0, per UTERM-063, so the byte type lands in place with no new version, after UTERM-063 M2.
  A program built before the byte type is refused by name at its first message that changed, and never reads a chunk
  under another meaning. On the exec wire, base64 appears only in replies to new commands, so this proposal does not
  move the exec protocol, which is at 0 and stays there. Amended 2026-11-27; see Decision Log.

Rationale: a byte type carries images, PDFs, and UTERM-020's 16 KiB body chunks at full size. Each caller reads with
a parser it already has and trusts: Janet's core `parse`, or the driver's own JSON library. The only new code that
touches page data is a serializer written in Swift. A C JSON reader in the helper would put page text through a new
memory-unsafe parser. Janet data notation alone would make every external driver write its own reader. Base64 inside
4096-byte strings would take thousands of round trips for one PDF. Converged in 2 passes. The second pass's caveats
are folded in, and the proposal re-check covers them.

### How the app bounds browser reads in flight

Original question:

An exec driver's read-result reaches it as a member command, and each reply carries one chunk. The app
keeps at most 4 MiB of unsent output per driver, and an overflow ends the driver. Pushed applet events share that queue.
A driver that sends every read for a large result before it reads its stdin fills the queue and is ended, with its run,
its powers, and its handles. "Large results" named no bound on reads in flight, and no chunk size for the exec wire.
Filed as [20261122-exec-browser-read-result-burst-ends-driver](../bugs/20261122-exec-browser-read-result-burst-ends-driver.md).
Candidates:

- The app holds a read-result reply until the queue has room, as UTERM-055 "How the app bounds reads in flight"
  settles for captures.
- The app refuses a read with `busy` when the queue is near full. Leaves undone: every driver needs retry logic, and
  `busy` becomes the normal path for a large result, timed by the pipe.
- The documentation states a chunk size and a count of reads in flight, and nothing enforces it. Leaves undone: a
  driver that misreads it is ended.

Decision: the app holds an exec read-result reply until the outbound queue has room for it, by the hold UTERM-055
settles for capture reads.

- On the exec wire, a chunk holds at most 512 KiB of raw bytes, the ceiling UTERM-055 "The frames' fields" settles. The
  app may return fewer bytes before the end, so a driver advances by the decoded length. A ScriptWire chunk still fits
  one reply.
- The reply waits until the queue has room for it below a threshold that keeps headroom for pushed events and other
  replies. The stdin writer signals each time it frees room, and that signal releases held reads in order.
- Held reads per driver are bounded by a count, and a read past it is refused with `busy`. The count is at least this
  proposal's per-run retained result cap divided by the chunk ceiling, with a margin for repeat reads. So a driver
  that sends every read for all its handles at once is never refused.
- A held read resolves its handle when it is sent, so a handle freed meanwhile answers as a freed handle does.
  Revocation and run end free every handle, so they fail every held read.
- M3 builds the hold, since it ships exec read-result first. UTERM-055 M1 routes capture reads through the same hold,
  and raises the count to cover both result pools.
- Skew: read-result is new in M3, so the hold and its `busy` refusal ship with its first release. The exec wire is at 0
  under UTERM-063, so nothing bumps. No existing message changes meaning. `busy` is already a code a driver sees from a
  full per-tab cap. Amended 2026-11-27; see Decision Log.

Leaves undone: pushed events alone still end a driver that never reads its stdin, as UTERM-028 accepts.

Rationale: the user chose the hold. A driver that sends every read before reading its stdin is the obvious pattern,
since replies are matched by request ID and arrive in any order. Holding makes that driver work with no new frame, and
keeps `busy` as an abuse limit. A refusal by queue room would make every driver write retry logic, and a driver that
passes its tests could fail in the field. Documentation alone ends the obvious driver. M3 builds the hold because the
queue puts M3 ahead of UTERM-055 M1, which waits on UTERM-054 M5, which waits on M3.

## Design Decisions (Open)

None.

## Risks

- **A controller with browser script acts as the user on any site it opens** — likelihood: medium, impact: high. It
  can read pages and submit forms signed in as the user. Mitigation: browser script is its own permission, its review
  says so, and it reaches only the controller's own tabs.
- **Cookie values leave the app** — likelihood: medium, impact: high. A session cookie a controller reads works outside
  uniterm. Browser cookies with browser navigation reaches any site's cookies, HttpOnly ones included, since navigation
  can load any origin. Mitigation: browser cookies is its own permission, limited to the origins currently loaded in
  the controller's tabs, and its review text says that with navigation it reaches every site.
- **A key press may reach a web view that has not become first responder** — likelihood: low, impact: low. "Trusted
  input" now focuses a tab before a key goes to it, so the web view holds first-responder status when the key arrives.
  The earlier risk, that WebKit refuses keys delivered without it, no longer applies. What remains is a focus move that
  fails. Mitigation: M6 requires a structured error then. Amended 2026-11-27; see Decision Log.
- **Page data in replies is hostile input** — likelihood: high, impact: medium. A page controls what run-script
  returns. Mitigation: the app's serializer enforces a per-result byte cap and a nesting cap, Janet reads the text with
  core `parse` and never evaluates it, and drivers read JSON with their own parsers, per "Result encoding".
- **The capability names become a published contract** — likelihood: high, impact: medium. Scripts will depend on them,
  and renaming one breaks them. Mitigation: names are append-only and never change meaning, per "Capability names and
  the unavailable error". A dropped feature leaves the set, and a script that checks membership falls back.
- **The descriptor rules ship from text no accepted document holds** — likelihood: medium, impact: medium. The
  descriptor format is 0, so a later change lands in place. Mitigation:
  UTERM-004 holds the rules, per "Who builds the permission descriptor rules". An unknown permission name refuses the
  whole descriptor by name, so an older package never reads under a new meaning.
- **A controller's code can outlive its run through site storage** — likelihood: low, impact: high. The rebuild ends
  every document, and new service workers are removed. Changes to other storage stay, and a page that reads them can
  act on them. A worker added on one host of a site that already had one survives. Accepted: removing site storage
  would delete the user's own data, and a worker script must be served by the site itself, so the controller needs a
  gadget on the site to plant code. A crash or force quit during a run skips the worker removal, since the run-start
  record lives only in memory.
- **Trusted input unlocks what user activation gates** — likelihood: medium, impact: medium. A page given trusted input
  can write the clipboard, open pop-ups, and enter fullscreen. ADR-09 keeps clipboard writes a separate power, and
  public WebKit API cannot block a page's clipboard write. Accepted: browser input's review text names these powers,
  and browser input is its own permission.
- **Unselected tabs may not render or take input** — likelihood: medium, impact: medium. Only the selected tab's web
  view is in the window, so a PDF can come out blank and input can be lost. Mitigation: the M4 and M6 checks require
  each command to work there or return a structured error, and UTERM-054 settles the capture's own states. Amended
  2026-11-28; see Decision Log.
- **WebKit may not target a held frame, or paint off-screen content** — likelihood: medium, impact: medium.
  Mitigation: M3's first check proves the held frame, and UTERM-054 M2 proved off-screen paint. `takeSnapshot` left the
  off-screen part blank, so full-page images come from rasterized PDF output. A failed held frame falls back to the main
  frame, and is recorded. Amended 2026-11-28; see Decision Log.
- **More scripted tabs keep a marker instead of a rebuild** — likelihood: high, impact: low. Unsent input and
  post-result pages are spared from either source, so a form the controller submitted keeps its scripted page behind
  the marker. Accepted by the user on 2026-11-21. The tab's menu offers a rebuild. The earlier risk of unreliable input
  attribution no longer applies, since nothing attributes input.
- **Result chunks on the exec wire become a published contract** — likelihood: high, impact: low. External drivers will
  read the base64 field. Mitigation: it appears only in replies to commands this proposal adds, and it follows the
  browser command schema's rules at 0.0, where a changed meaning takes a new name.
- **Large reads in flight end an exec driver** — likelihood: medium, impact: medium. A driver that sends every read
  before reading its stdin fills the 4 MiB outbound queue. Mitigation: the app holds a read until the queue has room,
  per "How the app bounds browser reads in flight". A driver that never reads its stdin can still be ended by pushed
  events, as UTERM-028 accepts.
- **The capability record holds at most 64 names** — likelihood: low, impact: low. The set is append-only, so the
  ceiling is permanent. Accepted: this proposal and UTERM-020 together need far fewer, and more would go in a new reply
  key.
- **UTERM-020 is accepted while this proposal is in design** — likelihood: high, impact: medium. Its Risks entry ties
  capability names to `uniterm/api-version`, which this proposal replaced. Its 16 KiB body chunks depend on the byte
  type from "Result encoding". Mitigation: UTERM-020 is updated when this
  proposal is accepted, per its Impacts entry.

## Milestones

### M1: Capabilities and permissions

**Status:** DONE

Starts after UTERM-005 M8. Amended 2026-11-28; see Decision Log.

- A capabilities command returns every capability this build implements, each reported as available. A name appears
  only once its command works. Amended 2026-11-29; see Decision Log.
- The reply comes from startup state, and a test shows it never waits on WebKit
- A command whose capability is off returns a structured error that names it, and the helper keeps running. The
  test turns a capability off through the applet's capability set, with no test-only switch
- The capabilities reply reaches Janet as a record keyed by keywords, and every name fits a record key
- A listed capability that cannot run now returns `failed`, never `unsupported-capability`
- The shipped helpers read `:bad-argument` from the capabilities command as an empty set
- The capabilities command needs no browser permission and takes no arguments
- Browser script, browser input, and browser cookies are typed permissions at edition 0, and their review text says
  this build grants no command for them yet. The pane capture power joins the descriptor by name at edition 0 with the
  same text, unless UTERM-054 M5 added it first. PDF output and find in page need it. UTERM-054 M5 moves it to edition 1
  with its capture text, and M4 here moves it to edition 2 with PDF output and find in page. Amended 2026-11-29; see
  Decision Log.
- A controller holding only browser read and browser navigation gets a structured error from a command that needs
  browser script, browser input, browser cookies, or pane capture, and a permission held at an edition other than the
  build's holds no power. Amended 2026-11-29; see Decision Log.
- An approval stored before these permissions existed covers none of them
- This proposal's three permission names and the pane capture name join the descriptor by name alone. A permission that
  names a version refuses the whole descriptor at load
- Browser read and browser navigation keep edition 0, since M1 adds no part to either, and their review text names
  only what they grant now. Each moves its edition in the milestone that adds a part, and an approval made before asks
  the user again then. Amended 2026-11-29; see Decision Log.
- Each command is gated on its own permission alone. Browser script with only the older browser read still runs
  run-script

**As built:**

- A command's schema now names an optional capability. Shared dispatch refuses a command whose capability the
  applet's set lacks, after the permission check, so a caller with no power learns nothing about the set. The applet
  holds the set, which the host passes in with the browser's other services at startup. No browser command declares a
  capability yet, so the refusal and the `failed` rule are proved on the powered fixture applet. M2 and later declare
  theirs, and prove each against the browser.
- The capabilities command names the pane, not a tab, since a script asks before it opens one. It answers at once from
  the stored set. The reply is `{:available {...}}`, and a name the set lacks is absent, never false. The set is empty
  in M1, since no named feature works yet. Each later milestone adds its names, so a script that trusts the reply never
  sends a command that nothing answers.
- The shipped helpers are a built-in `uniterm/browser` module with one helper, `capabilities`. It is registered beside
  `uniterm`, from the same place, and M2 adds the event helpers to it. A controller package's loader resolved only
  `uniterm`, so the import failed there. The loader now resolves the new module by name, and a packaged file of that
  name is never read. The lint reads the module's imports and counts a helper call as a sent command, so a file that
  declares pane control and only calls `capabilities` is no longer flagged as never using it.
- The pane capture name is `pane-capture`, added here, so UTERM-054 M5 reuses it. Every kind is at edition 0, and the
  review text of browser read and browser navigation names only what each grants in this build. The parts that later
  milestones add join the text with an edition bump then. See the Decision Log. Browser script, browser input, browser
  cookies, and pane capture grant no command in this build, so their sheets say so. The milestone that builds each
  kind's commands gives it edition 1 with its full text, and M4 gives pane capture edition 2 for PDF output and find in
  page.
- A permission held at an edition other than the build's holds no command power, in addition to asking again. See the
  Decision Log.
- The UI class `ControllerConsentUITests` shows the sheet's text, and `BrowserRemoteUITests` and `MarkerUITests`
  declare the two browser kinds. They were built but not run here.

### M2: Page events

**Status:** DONE

- Navigation started, committed, finished, and failed, server redirect, content process terminated, dialog opened, and
  frame appeared each appear in the tab's buffer. List-frames returns the live frames
- Next-events replies at once when events past the cursor exist, and after the timeout otherwise. Its timeout has a
  maximum
- Next-events returns only the event kinds the caller's permissions cover. Hidden events neither count as dropped nor
  end a wait
- Every pending reply completes exactly once on revocation, run end, pane close, tab close, the tab leaving the
  controller, content process loss, window close, caller disconnect, and app quit. A full per-window cap refuses with
  a structured error, and one caller cannot fill it and starve another
- A Ctrl-C during next-events takes effect within next-events' maximum timeout, and never ends the helper
- An exec driver gets a deferred reply matched by request ID, and sees `unsupported-capability` as a code string
- The per-run event byte budget holds across all of a run's tabs
- List-frames and frame-appeared are refused or hidden for a caller without the grown browser read or browser script
- A run holding only browser script, whose review text says this build grants nothing, gets no events or frames from
  the window. M3 reverses this, since browser script holds power from edition 1. Amended 2026-11-29; see Decision
  Log.
- A packaged `uniterm/browser.janet` file cannot shadow the built-in module
- A full buffer drops its oldest events, and the next reply reports how many
- A flood of events, such as a page that creates a thousand iframes, never pushes a reply past the reply cap and never
  blocks the main thread
- A URL over its field cap arrives cut with the truncated flag set, and a script cannot mistake it for a whole URL
- The buffer never stores event kinds the run's permissions do not cover, and a power allowed once for one command
  starts no record. Amended 2026-11-29; see Decision Log.
- A page restored from the back-forward cache lists its frames again, and a child cannot name another frame's parent
  or keep its siblings from being announced. Amended 2026-11-29; see Decision Log.
- A reply stays under the script reply cap when every message is control characters, and the dropped count covers only
  kinds the caller may see. Amended 2026-11-29; see Decision Log.
- Closing the tab or ending the run discards the buffer, and a later read returns a structured error
- The shipped helpers wait for one event type and call a handler per event, and both report dropped events
- `(import uniterm/browser)` works in a script run, a controller package, and the REPL, and its helpers load before the
  sandbox applies
- A reader made before a navigation sees that load's events, even when the load finishes before the first read
- A tab's own first load is observable from the cursor that open answers with, even when the load finishes before the
  first read. Amended 2026-11-29; see Decision Log.
- A `wait-for` that meets a dialog calls `:on-dialog`, or raises with the dialog when there is none
- `wait-for` on a kind the caller's permissions hide fails clearly instead of running to its deadline
- An `each-event` handler that calls `wait-for` on the same reader neither loses nor repeats events
- A tab the controller did not open has no buffer
- Browser read moves to edition 1 with the events and frames it grows into, and its review text names them. An approval
  made at edition 0 asks the user again before it covers them. Amended 2026-11-29; see Decision Log.
- The capabilities command reports `browser/events` and `browser/frames` once their commands work, and no name before.

**As built:**

- A tab the controller opened keeps a buffer of page events, held by a hub the applet owns. The tab reports each
  delegate callback to the applet, which stores it when the owner's powers cover its kind. A tab leaving its owner
  drops the buffer and fails every call waiting on it. Sequence numbers rise by one for each stored event, so the gap
  after a cursor is the dropped count. The buffer survives a web view rebuild.
- The numbers are in "Buffer size and event contents". Bounds on count, bytes, and the run are tested with a small
  budget in place of a flood. The flood check loads a page of a thousand iframes: the replies stayed under 8 KiB, 748
  events were reported dropped, and the longest gap between main-thread turns stayed under a second. The page does its
  own work in its content process.
- The hub learns a caller's powers from the commands it sends, and keeps their union. A power granted for one command
  counts as seen, and a reply still filters by the powers of the command that asks. A tab's events before its owner's
  first command are not kept, so a script makes its reader before the action it follows.
- Browser read sees the navigation, redirect, process loss, and frame kinds. Browser script sees dialog and frame
  kinds. Browser script holds no command power in this build, since its review text says it grants nothing. A set in
  the permission editions names the kinds with no power, and the window drops them. M3, M5, M6, and UTERM-054 M5 each
  take their kind out of it. Next-events and list-frames take browser read or browser script, with browser read the one
  a program is asked for.
- Dialog events carry an ID, the kind of dialog, and the message cut to its cap. The ID is what M3's answer command
  names. No caller can read one until M3, so the shape is checked at the applet's own layer with the power given
  directly.
- Frames: a document-start reporter in the controller world reports each document. Its link nonce joins a subframe to
  its parent, and a parent takes a nonce only from one of its own direct child windows, at most eight from each. The
  table drops a frame when its document leaves, and a page restored from the back-forward cache announces its frames
  again on `pageshow`. A spike with a same-origin and a cross-origin iframe proved the parent link and the origin. The
  first flood run showed that evicting early frames before their parents reported lost 750 of 1000 announcements, so
  waiting frames have their own cap of 1024. Review found that a child could fill its parent's room, and that a page
  could relay a nonce to name the wrong parent. Both are tested with a page that does it. A real back navigation
  showed the page cache applies, and the restored page listed no frames until `pageshow` re-announced them.
- The reporter is installed on a tab when a controller first owns it, and on a web view rebuilt after that. A tab the
  user browses carries none.
- Open answers with the buffer's starting cursor, so a reader made after open sees the load open began. A power the
  user allowed once for one command starts no record, since the host marks the powers that stand for the run. The
  dropped count covers only kinds the caller may see, over the last 4096 drops. Events count at their worst encoded
  size, and a cut keeps a letter with its combining mark.
- Dispatch gained a per-grant cap on pending replies, an alternate permission on a command, and the caller's held powers
  on a delivered command. Browser read moved to edition 1, and its sheet names loads, redirects, failures, process loss,
  frames, and origins. A stored approval at edition 0 asks again, tested at the trust layer.
- The `uniterm/browser` module gained `events`, `wait-for`, and `each-event`. Deadlines use `os/clock`, which the
  sandbox allows. The REPL and a script run each stop at a Ctrl-C when the held call returns, and the longest hold is 30
  seconds. The lint counts the new helpers as sent commands.
- A driver sees `unsupported-capability` as its code string. The exec check uses a fixture applet, since an exec driver
  cannot attach to the browser pane itself.
- The sheets and the UI were not seen on screen, since UI runs could not start. The UI classes reached are
  `ControllerConsentUITests`, `BrowserRemoteUITests`, and `MarkerUITests`.
- See the Decision Log entry of 2026-11-29 from M2 for the amendments.

### M3: Page JavaScript and dialogs

**Status:** DONE

Amended 2026-11-29; see Decision Log.

- A held `WKFrameInfo` still targets its frame later, including a cross-origin frame, or the result is recorded and
  run-script goes main frame only
- Run-script passes typed arguments and returns a handle. Read-result returns the promise's value or its error. The
  slot is freed on discard, at run end, and on revocation, so a script can retry a chunk
- A burst of events between run-script and read-result never loses the result
- A script can discard a handle. A full per-tab cap refuses run-script with a structured error that says how to free
  a slot. The applet's `busy` reaches Janet as `:refused`, so the check reads the code an exec driver sees
- A `confirm()` called from a run-script appears as the next event. The script answers it, then reads the result
- A controller-world run-script on a frame after a same-origin navigation inside it returns a structured error
- A report forged by controller code cannot change another frame's ID or token, or push events past the caps
- A page-world run-script on a frame whose origin changed, or whose origin is opaque, returns a structured error. Its
  origin read uses a value page script cannot override
- A page-world run-script on a document that loaded before the controller owned the tab returns a string, number,
  boolean, or null correctly, and refuses any object result with a message that names the ways out. A page that
  replaced its builtins, or returns a Proxy or a `new String`, never crashes the app or passes an object, and the app
  still runs the next script
- PDF, find, and cookie handles count toward the per-tab handle cap
- Serializing a script's result happens off the main thread
- A result whose UTF-8 text crosses a chunk boundary inside a multi-byte character arrives whole
- `{a: null}`, a key such as `"foo bar"`, NaN, the infinities, and a Date each arrive in the stated mapping, in Janet
  and in an exec driver's JSON
- Escaping round-trips through `parse` for every byte sequence, under a fuzz test. Doubles such as 0.1, 5e-324, and
  1.7976931348623157e308 round-trip exactly
- `await-result` refuses text that is not exactly one complete form
- A result nested past the nesting cap, or larger than the byte cap, is refused before it is sent
- A handle made by one caller kind refuses a read by the other
- A scripted tab with an open dialog at run end keeps the dialog with the user, and is rebuilt once it is answered.
  The old web view is detached before WebKit's completion handler gets the answer, so page code never resumes
- `await-result` discards its handle on success, on error, and on interrupt. A loop of 100 run-script and
  `await-result` calls never hits the per-tab cap
- Read-result on an unfinished handle replies with something a script can tell apart from a result
- A controller-world run-script on a frame whose document changed since its ID was reported returns a structured
  error, and so
  does a frame the reporting script never ran in, such as a script-created `about:blank` frame. Neither runs in the
  main frame
- A result larger than one reply is read in chunks under its handle up to its byte cap, and refused above it. A
  malformed result is refused with a structured error
- On the exec wire, a read-result chunk's result is `{"data":d,"offset":o}`: the chunk's bytes as a base64 string, and
  the raw byte offset it starts at. These are the keys UTERM-055 "The frames' fields" settles for every exec byte chunk
- An exec read-result chunk holds at most 512 KiB of raw bytes, and fits the 1 MiB frame cap after base64 and the
  envelope. A test reads chunks shorter than the ceiling and joins them by decoded length
- An exec driver that sends every read-result for a result at the per-result cap before reading its stdin receives
  every chunk and is not ended
- An exec read past the held count is refused with `busy`, the driver is not ended, and the same read works once the
  driver reads its replies
- A held read is released when the writer frees room, with no event needed to wake it
- A held read resolves its handle when it is sent, so a handle freed meanwhile answers as a freed handle does.
  Revocation and run end fail every held read
- Run-script and injection choose the isolated or page world from two values. No call can reach uniterm's own worlds,
  and a run-script cannot post to the unsent-input tracker's handler
- Removing a controller's injections leaves uniterm's own user scripts in place
- An injected script runs at the chosen time in the chosen frames on later loads
- An alert, a confirm, and a prompt in a controller tab each appear as an event, and answer-dialog answers them
- A dialog waiting for its answer never blocks the main thread
- A tab that is not selected holds the user's view of its dialog until it is selected, and the script can answer it
  meanwhile
- A dialog in a controller tab takes the first responder as any tab's dialog does, when its pane held focus
- A click or key press that began on one dialog never answers a dialog shown after it
- A dialog dismissed at once, over the held limit or after "stop dialogs", reports as already answered, and
  answer-dialog on it returns a structured error
- In a controller tab whose run holds browser script, the dialog card says a controller drives the tab
- Injection returns an ID that remove names, each tab caps its injections, and removal applies to loads that start
  after its reply
- One owner keeps each tab's user-script list. The frame reporter runs ahead of every controller injection, and
  removing injections leaves it in place. Removing the unsent-input tracker's scripts leaves media capture, frame
  reporting, and controller injections in place
- A web view rebuilt during a live run reinstalls the controller's injections. One rebuilt after run end does not
- At run end or revocation, every scripted tab is rebuilt with no injections, unless it holds unsent input. Input
  the controller typed spares the tab as input the user typed does
- A tab spared for unsent input keeps its marker until its scripted history entry is gone
- A run-end rebuild never resends a form and never asks. A post-result page is spared from the rebuild, whether the
  user or the controller caused the post, and keeps its marker until its scripted history entry is gone
- A scripted page in the back-forward cache is gone after the rebuild, so Back loads it anew
- Service worker registrations new since run start on scripted sites are gone after run end. Registrations a site
  already had remain
- The rebuild waits only for an open dialog, and the tab shows the marker meanwhile. A download, external-app, or
  resend question open at run end is answered no
- The run-start worker record covers every site's registrations, since the scripted sites are not known yet
- App quit runs the worker removal, or records that it did not
- Whether session storage survives a run-end rebuild is recorded
- A lone surrogate in a JavaScript string maps by a fixed rule in both forms
- A result WebKit hands over far past the byte cap is refused without blocking the main thread
- The fresh web view has no controller injections and default page settings, and takes key focus back when the old
  one held it
- The run-start worker record finishes before the run's first script runs
- A tab that is not rebuilt shows the marker, and its tab menu offers "Rebuild Tab". A same-document navigation does
  not clear it, and
  going back to a cached scripted page shows it again
- "Rebuild Tab", chosen from the tab's menu or from the palette on a tab that holds unsent input, asks the existing
  unsent-input question first. Declining it rebuilds nothing and keeps the marker. A tab with no unsent input rebuilds
  at once. The call that performs a marker's action returns at once, per ADR-08, so the question never holds the
  menu or the palette
- A pop-up opened by a scripted document during the run is rebuilt or marked like the others
- A relaunch and an undo run none of the controller's injected scripts
- The capabilities command reports `browser/run-script`, `browser/inject-script`, and `browser/dialogs` once their
  commands work, and no name before.
- Browser script moves to edition 1 with its commands and events, and its review text names running script, answering
  dialogs, and reading and changing the page signed in as the user. An approval made at edition 0 asks the user again
  before it covers them. The kind starts to hold command power, which it did not at edition 0. Amended 2026-11-29; see
  Decision Log.

**As built:**

- The byte carrier and the handles are shared applet-contract pieces, so UTERM-054 M5 and UTERM-055 M1 reuse them. An
  applet reply may carry named byte fields beside its JSON object. A script receives each as an immutable string,
  through a new byte value on ScriptWire that holds up to 56 KiB. An exec driver receives the same bytes as a base64
  string in the same field. Dispatch has a second submit for a caller that reads bytes as bytes, and the existing one
  flattens them. A command now carries whether a script or an exec driver sent it, since a result is kept in the
  form its caller reads.
- A result store keeps each result under a handle, outside the event buffer. A slot belongs to one grant, one tab, and
  one kind of caller. A tab holds 16 handles. A result keeps at most 16 MiB, and a run 32 MiB. One budget for the whole
  app adds up every store, the panes' stores and each window's capture store, so those two caps hold for a grant across
  all its windows and for a tab across its stores. Amended 2026-11-29; see Decision Log. A chunk is at most 48 KiB for a
  script and 512 KiB for a driver. Read-result answers a chunk as `data` and `offset`, which is exactly the key pair
  UTERM-055 settles for the exec wire, and the end of a result is an empty chunk. An unfinished handle answers
  `pending`, and a failed one answers the error. A read does not free the slot. PDF, find, and cookie work does not
  exist yet, so the check that their handles count toward the cap is met by the store's test with a second kind of
  work. M4 and M5 reserve their handles in the same store and name the permission each handle is read under.
- Run-script wraps the script's body in the page's own call. The wrapper checks the frame first, and then copies the
  result into JSON text and returns that string, so WebKit never converts an object the page built. A spike showed
  that WebKit's own conversion of a result that contains itself crashes the app. Review showed that a copy which calls
  page globals, or trusts a Date by its string tag, can be made to hand a page object back. The copier now runs from
  builtins captured before any page script. A page-world call finds it under a random name that a document-start user
  script defined as neither writable nor configurable, and an isolated call builds it in its own world. It accepts a
  Date only by the engine's brand check, writes only strings it built, and reads page objects only through the captured
  builtins. The text is parsed and written off the main thread. A result is written in Janet notation for a script and
  JSON for a driver. Beyond the stated mapping, `undefined` is null, a field holding `undefined`, a function, or a
  symbol is left out, a lone surrogate is U+FFFD, and a function, a symbol, a big integer, and a DOM node are refused.
  Doubles round-trip exactly through Janet's reader, except negative zero, which that reader reads as zero.
- A spike with a same-origin and a cross-origin frame showed that a held frame object still targets its frame, so
  frames stay in. It also showed two things the text had not. A frame object kept from an older document still reaches
  the frame, now holding a newer document, so the in-call token check is what protects. And frame objects have no
  usable identity, since two objects from one frame are neither identical nor equal. Reports therefore cannot be
  bound to a frame by its object. Each reporter keeps a secret in its own closure, and a report that retires a frame
  or links a child must carry it. See the Decision Log.
- A controller-world run checks the token the frame reporter keeps in that world. A page-world run checks
  `location.origin`, which the page cannot override, and refuses an opaque origin at once. A call chooses one of two
  worlds. Argument names must be plain identifiers and may not start with uniterm's own prefix.
- One owner keeps each tab's user-script list, and rebuilds it in the fixed order. Removing the unsent-input
  tracker's scripts now leaves the others in place. The frame reporter exposes its token to the controller world.
  Injections survive a rebuild while the run is live, and the run's end removes them before any rebuild.
- Dialogs: answer-dialog accepts, dismisses, or supplies prompt text. A dialog the browser dismissed at once reports
  `answered`, and answering it is an error, as is answering one the user answered first. The card says a controller
  drives the tab when the tab's owner holds browser script. The card ignores a press that began on an earlier
  dialog, and a repeated key. The press guard is proved on the card, since AppKit runs the mouse's tracking loop.
- Run end rebuilds each tab a run scripted, after removing the run's injections, results, and new workers. A tab is
  scripted when any of its documents was, even one it left, since the back-forward cache can bring it back. A tab
  holding unsent input or a post result is spared and marked. The marker follows the main document by the token its
  reporter made, so a same-document navigation keeps it and a page restored from the cache brings it back. A post
  result's page counts as scripted for this. A pop-up opened by a scripted page belongs to the same run. A rebuild
  that finds a dialog waits for its answer, and the answer rebuilds the tab with the old view gone first, so the page's
  next request never reaches the server. "Rebuild Tab" returns at once and asks the unsent-input question in a task.
  A fresh view takes the focus back. A scripted page in the back-forward cache is gone after the rebuild, and session
  storage does not survive it. A download, external-app, or resend question open at run end is answered no by the
  rebuild's own replacement of the view, which recovery from a lost process already does. No test opens each of the
  three.
- Service workers: the run-start record is fetched when a run's first script or injection arrives, and that script waits
  for it. At run end the store is read once, and exactly the records read that the record lacked, on a site a scripted
  tab loaded a document from during the run, are removed. The removal is bounded at five seconds. A removal not done by
  then is logged as not done, which is what quit leaves, since it cannot wait. A browser store with no identifier
  reports no registration records, so the worker tests use a persistent store under a throwaway identifier.
- The exec hold keys on the command name `read-result`, so it covers a driver's own pane and a member pane, which is
  the path a browser takes. A held read runs when the outbound queue has room for a full chunk under a 3 MiB threshold.
  The writer's own signal wakes held reads, with no event needed. A read past 80 held reads is refused as `busy`,
  and the driver is not ended. Revocation fails every held read. UTERM-055 M1 routes its capture reads through the same
  hold, and raises the count to cover its pool.
- Browser script is at edition 1, leaves the set of kinds that grant nothing, and holds command power. Its sheet names
  running JavaScript as the signed-in user, answering dialogs, and the dialog and frame events and the frame list that
  next-events and list-frames give it in place of browser read. The capabilities reply names run-script,
  inject-script, and dialogs. Its display text, which the controllers window shows, names the same coverage as the
  sheet. The `await-result` helper joins chunks and reads exactly one form with the parser object, since core `parse`
  ignores a second form. A `run-script` helper returns the handle. A handle a form's `run-script` made, and has not
  yet been returned to the script's own bindings, is guarded in the shim. When an interrupt is waiting after a call,
  the shim sends the discard that the interrupted fiber's cleanup would have sent, since Janet pauses such a fiber and
  runs no cleanup. Each form and each run starts with no guarded handle, so a handle an earlier form made is never
  freed by a later interrupt.
- The UI classes reached are `ControllerConsentUITests`, `BrowserRemoteUITests`, `BrowserUITests`, and
  `MarkerUITests`. No UI test shows the dialog card with a controller note, or the browser script sheet, so neither
  was seen on screen.
- A page-world run on a document that loaded before the controller owned the tab has no copier, since the copier is
  defined at document start. Such a run returns a primitive result as a tagged string that the app reads, and refuses
  every other result. The run tests the result with `typeof`, joins it to a tag with `+`, and reads `length` only on a
  primitive string, so it calls nothing the page can replace. The string bound is the copier's. A page-defined function
  under the copier's random name on such a document would be called, as before, since the name is secret.
- The run cap and the per-tab handle cap are counted in one budget for the whole app, not inside each store. The window
  set owns it and gives it to each window, and each window gives it to its capture store and to each applet as the
  applet takes a pane, through the applet contract. A grant that keeps a PDF in one pane and a capture in another, in
  one window or two, spends one run cap, and a tab that holds both spends one handle cap. The budget sums its stores and
  holds them weakly, so a closed pane adds nothing, and a pane that moves to another window stays in the same budget.
  A driver's owner number was unique only within its window, so two windows' drivers with one number would have been
  counted as one grant, and one program's results could have failed another's captures. The window set now issues the
  numbers from one counter, so every driver run has an app-unique owner and grant. The number is internal and on no
  wire.
- See the Decision Log entry of 2026-11-29 from M3 for the amendments.
- On 2026-12-07 user28 reviewed the screenshots of `uterm-019-m3-dialog-controller-note`, taken on "File the
  accessibility stall under a page's dialog" with 7 uncommitted files, and they look right.

### M4: Capture and page settings

**Status:** DONE

Amended 2026-11-29; see Decision Log.

Builds no snapshot command. A viewport or full-page snapshot is UTERM-054's host capture, and UTERM-054 M2 builds the
full-page route and its clamp.

- PDF output returns a handle, and its document is read in chunks
- PDF output and find in page need the pane capture power, and a controller without it gets a structured error that
  names the power
- Retained result bytes are capped per result and per run, and a result over its cap is refused
- User agent, zoom, and print-media emulation apply to the tab and are never saved in the layout
- At run end or revocation, user agent, zoom, and print media reset before any run-end rebuild
- PDF output of an unselected tab either works or returns a structured error
- WebKit renders and encodes a PDF off the main thread, in its web content process, and the app only checks the
  document's header and holds the bytes it was handed. Amended 2026-11-29; see Decision Log.
- Find in page returns a handle, and its match result arrives under it. The check records whether find moves the scroll
  position or shows a highlight
- Browser navigation moves to edition 1 with user agent, zoom, and print-media emulation. Pane capture moves to edition
  2 with PDF output and find in page, after UTERM-054 M5 moved it to edition 1 for capture. Each review text names its
  new parts, and an approval made at an earlier edition asks the user again before it covers them. Amended 2026-11-29;
  see Decision Log.
- The capabilities command reports `browser/pdf`, `browser/find`, and `browser/page-settings` once their commands work,
  and no name before.

**As built:**

- Three commands join the browser schema in place at 0.0. `pdf` and `find` need pane capture. `set-page-settings` needs
  browser navigation. Each answers at once, `pdf` and `find` with a handle. The handle is reserved in M3's result store,
  so it counts toward the tab's 16 handles and the per-result and per-run byte caps, and run end, revocation, and tab
  close free it. A result over a cap is read as an error that names the cap, and its event says it failed. The result
  is read with M3's `read-result` under pane capture alone, in the form the caller reads. The bytes of a PDF are
  raw, and a find's answer is `{match-found: bool}`, in Janet notation for a script and JSON for a driver.
- A `capture-finished` event names the handle, the command, the byte size, and whether it failed. Pane capture gates it,
  and `next-events` now accepts pane capture alone, so a controller with no browser read or script can wait for its
  PDF. Each await helper waits for the one event its handle ends with, and fails at once with `:hidden-kind` when the
  program cannot see it. New helpers are `pdf`, `find-text`, `await-bytes`, `await-find`, and `page-settings`. A failed
  PDF or find raises `:capture`. The find helper is not named `find`, since that shadows a core function. A helper's handle is guarded
  as `run-script`'s is, so an interrupt frees it.
- A PDF covers the whole page. WebKit's default rect is the view's bounds, so the PDF takes the content size from the
  capture world, as UTERM-054's full-page route does, and asks for a rect of that size. A page's script can report any
  content size, and the byte caps apply only after WebKit wrote the document. So the size is cut to the full page
  image's pixel limits before WebKit is asked, as UTERM-054's full-page route cuts it. A page past them is cropped to
  its top left, never scaled and never refused, and the `capture-finished` event carries `clamped`. A test shows a page
  claiming a height of 400 million points is asked for a rect inside the limits.
- WebKit renders the PDF in its web content process, so the app has no encoding step to move off the main thread. The
  check is amended to say so. The app checks the `%PDF-` header and stores the bytes as handed.
- A page that waits on a dialog of its own refuses `pdf` and `find` with `failed`, as a capture refuses a blocked page.
  A page process that ends fails a handle still waiting, with `interrupted`, since WebKit may never complete the call.
  A call on a tab that has loaded nothing is refused with `failed`.
- A PDF and a find of a tab that is not selected work. The test hosts the pane in a window, opens a second tab, and
  reads both from the first. WebKit completes both for a web view that is not on screen.
- Find moves the page. A match is selected in the page, which is the highlight, and is scrolled into view. A test
  records both: the scroll position goes from 0 past 3000 points and the selection holds the match. A miss changes
  neither. The command's description, the review text, and `docs/scripting.md` say so. WebKit has no public call to clear
  the selection, so none is built. Find under the pane capture power therefore changes what the tab shows, which
  "Full-page snapshot" rejected for scroll-and-stitch. It is left as the proposal decided it, with the review text
  naming it, and flagged for the user.
- Page settings live on the tab. The user agent, zoom, and print media apply to the web view on screen and to every web
  view the tab builds while the run lives, such as after a content process loss. They are never in the description,
  and a pane rebuilt from one has a tab with the browser's own. Run end and revocation restore every ended tab. A tab that was only given settings, and a tab a run's end spares, keep
  their web view with the browser's own. A fresh web view after a rebuild carries none. A user agent must be printable ASCII with no line break, so it cannot add a header.
- Browser navigation is at edition 1 and pane capture at edition 2. Each sheet and display text names its new part, so
  an approval at an earlier edition asks again. The pane capture sheet says a find reveals any text the page holds.
- The UI classes the change reaches are `ControllerConsentUITests`, `BrowserRemoteUITests`, and `BrowserUITests`, for
  the sheets and the controller path. No UI test shows the sheets with the new text, a PDF, or a find, so none was seen
  on screen.
- `docs/scripting.md` had no section for the `uniterm/browser` module from M1 to M3. M4 to M6 first added a section each.
  A later review merged them into one Browser section that also covers M1 to M3.
- The order of the run-end reset and the rebuild leaves no observable difference. A rebuilt view that was built with the
  settings has them reset on it before its load asks the network for anything, so the first request after a rebuild
  carries the browser's own user agent either way. The test asserts that end state, and a swapped order passes it.
  The test seam that showed the order is gone, since it pinned a detail nothing could see.
- See the Decision Log entry of 2026-11-29 from M4 for the amendments.

### M5: Cookies

**Status:** DONE

Amended 2026-11-29; see Decision Log.

- A script reads and writes cookies, HttpOnly ones included, for an origin currently loaded in its tabs. Each call
  returns a handle, and its completion event is gated by browser cookies
- A cookie for any other origin is refused with a structured error
- Browser cookies' review text says it reaches every site when held with browser navigation, browser script, or
  browser input
- A cookie write with a `Domain=` attribute is refused with a structured error, so every write is host-only and no
  write reaches an origin the tabs have not loaded
- The capabilities command reports `browser/cookie-store` once its commands work, and no name before.
- Browser cookies moves to edition 1 with its commands, and its review text says it returns session cookies, HttpOnly
  ones included. An approval made at edition 0 asks the user again before it covers them. The kind starts to hold
  command power, which it did not at edition 0. Amended 2026-11-29; see Decision Log.

**As built:**

- Two commands join the browser schema in place at 0.0, both needing browser cookies: `get-cookies` and `set-cookie`.
  Each takes an `origin` and answers at once with a handle in M3's result store. It counts toward the tab's 16 handles
  and the byte caps. It is read and discarded with `read-result` and `discard-result` under browser cookies alone,
  which was already in those commands' permission lists. The event is `cookies-finished`, with the handle, the command,
  the byte size, and whether it failed. Browser cookies gates it, and `next-events` accepts browser cookies alone.
- An origin is a scheme, host, and port, filled with the default port. A call is refused with `not-owned` unless a tab
  the caller opened last committed that origin. The user's tabs and another controller's tabs do not count. The store
  holds every site's cookies and filters nothing, so the app filters. A read returns the cookies whose domain matches the
  origin's host and whose secure flag meets the scheme. It does not match a path.
- Every write is host-only. A write that names a `domain`, even the host's own, is refused with a structured error that
  says the cookie would reach hosts the controller's tabs have not loaded and to leave `domain` out. A cookie with a
  `Domain=` attribute is sent to the host's subdomains, and a parent's reaches the host's siblings, so no domain cookie
  can honor "limited to the origins in the controller's tabs". The RFC 6265 section 5.3 and public suffix code that an
  earlier draft of this milestone held is gone, and nothing accepts a domain cookie. WebKit's own store was probed and
  stores `com`, `co.uk`, and a host that no page loaded, so no rule is left to it.
- A secure cookie needs an https origin. A name takes no separator, space, or control character, and a value takes no
  semicolon or non-ASCII byte. The pair is at most 4096 bytes. An `expires` in the past is refused, because the store
  keeps the cookie it holds when given an expired one, so a write would read as a removal and remove nothing. Foundation
  cuts a life past about 400 days to 400. There is no command to remove a cookie, which the checks do not ask for. A
  `same-site` is `lax` or `strict`, since Foundation has no value for `none`.
- The store is the browser's shared persistent store, per UTERM-005 "Website data". A cookie a controller writes stays
  after its run ends, as a cookie a page sets during the run does. "Reach of the run-end cleanup" already accepts that
  other site storage stays. The review text says so. A test pins it.
- Browser cookies is at edition 1 and left the set of kinds that grant nothing. Its sheet says it returns session
  cookies, HttpOnly ones included, which work outside uniterm, that it reaches every site when held with browser
  navigation, browser script, or browser input, and that a written cookie stays. An approval at edition 0 asks again.
- The capabilities reply adds `browser/cookie-store`. The helpers are `get-cookies`, `set-cookie`, and `await-cookies`,
  which raises `:hidden-kind` at once and `:cookies` for a failed call. Their handles are guarded as `run-script`'s are.
  `docs/scripting.md` has a section.
- The UI classes the change reaches are `ControllerConsentUITests`, `BrowserRemoteUITests`, and `BrowserUITests`, for the
  sheet and the controller path. No UI test shows the new sheet text.
- A host-only cookie is sent to every port on its host, and to https there, as RFC 6265 has it. The origin a call
  names must be one a tab loaded, but the cookie itself is isolated by host, not by scheme and port. The docs and the
  sheet say so. The sheet also says a written cookie changes what the user's own tabs on that site send, including
  their sign-in.
- See the Decision Log entry of 2026-11-29 from M5 for the amendments.

### M6: Trusted input

**Status:** DONE

Amended 2026-11-27; see Decision Log.

- A key event delivered to a controller tab's web view reaches the page as trusted input
- Clicks, scrolls, and typing reach the page as trusted events
- A synthesized click moves focus as the user's click does, and keys then go to that tab
- A key press sent to an unfocused tab of the controller first focuses that tab, then reaches the page as trusted
  input. If the focus move fails, the result is a structured error and no key is delivered
- Input to an unselected tab returns a structured error, delivers nothing, and does not select the tab. Amended
  2026-11-29; see Decision Log.
- Input is bounded. A point must lie inside the page, a click is at most three presses, typed text is at most 512
  characters, and a scroll is at most 10000 points on each axis. Amended 2026-11-29; see Decision Log.
- Browser input's review text says trusted input lets a page open pop-ups, write the clipboard, enter fullscreen, and
  play sound
- A synthesized click counts as the user's click for uniterm's own gates on downloads, pop-ups, and links to other
  apps, as in any tab
- A synthesized Cmd-W, Cmd-T, or other window key never reaches the window or the app menu
- The capabilities command reports `browser/pointer-input` and `browser/key-input` once their commands work, and no name
  before.
- Browser input moves to edition 1 with its commands, and its review text names synthesized mouse, key, and scroll
  input and the powers user activation unlocks. An approval made at edition 0 asks the user again before it covers
  them. The kind starts to hold command power, which it did not at edition 0. Amended 2026-11-29; see Decision Log.

**As built:**

- Four commands join the browser schema in place at 0.0, all needing browser input: `click`, `scroll`, `press-key`,
  and `type-text`. Each acts at once and answers with the number of events it sent. None makes a handle or an event.
  `click` and `scroll` carry `browser/pointer-input`, and `press-key` and `type-text` carry `browser/key-input`. Both
  names joined the capabilities reply with the commands. The helpers are `click`, `scroll`, `press-key`, and
  `type-text`, with a section in `docs/scripting.md`.
- Events are built in the process and handed to the tab's own web view, which runs its handlers for mouse move, press,
  release, wheel, key down, and key up. Nothing is posted to the application, so no event travels the window's key
  route. The page logs them as trusted. A mouse-down and a key-down carry user activation. A click handler can open a
  pop-up, which a page's own script cannot. WebKit reports no activation on a mouse-up or a click in the page's log, so
  the pop-up test is the proof for a click.
- A click, a scroll, and a key press move keyboard focus to the tab's view unless it or a view inside it holds focus.
  The move is `makeFirstResponder`, as the pane's own focus is. A move AppKit refuses answers `failed` and sends
  nothing. No code path makes the window key or activates the app. A test shows the harness window stays non-key and the app's
  active state is unchanged, which proves no more than an unordered window allows.
- The target is a tab the caller opened that is the selected one and is in a window. Any other tab answers `failed`
  with "not selected", or "no window" when no window shows it. Input never selects a tab. This is the structured-error
  half of the choice the check left open, since the tab has no view on screen to receive an event.
- A click is a pointer move, then a press and release for each of one to three clicks, with a rising click count. A
  scroll is a continuous wheel change of pixel deltas and the end of the gesture. A positive delta scrolls down or
  right. A web view drops a pixel wheel with no phase, which is built in. It also drops a wheel that arrives before
  the page's first frame has been committed, and the app has no signal for that. A scroll reply says the events were
  sent, and a scroll straight after a load may move nothing. The schema summary, the helper, and the docs say so. A
  test that waits for two rendering updates sees the first scroll land, eight times in eight tries. That is a timing
  inference, not a signal the app could rely on, so the command does not wait on it.
- Keys follow a US keyboard. A character with no key is sent with the character and no key code. A letter with shift
  carries the shifted character. A newline is the enter key. A control character in text is refused.
- A synthesized key meets four guards. Nothing posts one. The web view's key equivalent returns false for a marked
  event. The main window's key route returns false for one, before the menu. A command modifier is refused at the
  command with `bad-argument`, since a command key is a window or menu key. A control or alt chord reaches the page and
  nothing else.
- A synthesized click reaches the view's own mouse-up handler, so uniterm's gates see the user's click. A link to
  another app hands off to the window, a download link downloads with no question, and a pop-up opens a tab.
- Browser input is at edition 1, and the set of kinds that grant nothing is empty. Its sheet names mouse clicks,
  scrolling, key presses, what user activation unlocks, and that no window or menu key goes out. The helper that wrote
  "grants nothing" sheets is gone. An approval at edition 0 asks again. Browser input holds command power now.
- Input is bounded per call only. Nothing limits how often a script calls it. Each call moves keyboard focus to the
  controller's tab again, and so takes it from the user's pane. What exists across time is the owned-tabs target, the
  visible control badge with its Revoke, a revoke that stops queued commands at delivery, and a dispatch queue that
  delivers a bounded number per turn. None of those caps input, and ADR-14 P15 says a standing grant is not a bound.
  This gap is the same for every command that claims the user's attention, and input is the most direct case. Best
  guess, run. See the Decision Log.
- A Tab key press does what the user's Tab does. At the last focusable element it may move the keyboard to another pane
  of the same window.
- Not built: right and middle buttons, a pointer move alone, drag, and a command key. The checks ask for none.
- The window-key and focus behavior has no UI test. The route that would carry a real Cmd-W is not reachable from a
  synthesized event, and the unit tests prove the guards on the route and the web view. The UI classes the change
  reaches are `ControllerConsentUITests`, `BrowserRemoteUITests`, and `BrowserUITests`.
- Browser input's sheet and display text say a click counts as the user's for downloads and for links to other apps. A
  click on a download link saves the file with no question, and one on a link to another app is handed on as the
  user's would be, which may still ask. The pane capture sheet says that held with browser navigation a capture or a PDF
  shows any site the user is signed in to.
- See the Decision Log entry of 2026-11-29 from M6 for the amendments and the best guesses.
- On 2026-12-07 user28 reviewed the screenshots of `uterm-019-m6-browser-powers-review`, taken on "Add UI tests for the
  hand-check reviews and the checks a test can read", and they look right. The tester noted that the review is very
  long, and asked whether what it asks for could be easier to take in.
- On 2026-12-07 user28 ran the hand check `uterm-019-m6-trusted-click-sound` on "Record user28's hand-check results", in
  the Debug build on macOS 26.7.3, and it failed. The tester saw none of the expected results. The helper script had
  never run against the app. The check stays outstanding.
- On 2026-12-07 user28 ran the hand check `uterm-019-m6-trusted-click-sound` on "Record the user's review of the
  reworked menus, strip, and history labels", in the Debug build on macOS 26.7.3, and it passed. The helper now waits
  with `os/sleep`. The tone played, and the page recorded a trusted click for the tone, the clipboard write, and the
  pop-up. The paste showed the written text.

## Decision Log

- 2026-11-11: Drafted from the findings note `spec/reports/20261111-wkwebview-automation-vs-cdp.md`. The user chose a
  bounded event buffer read with a cursor, over a push stream and one-shot waits, after seeing a sketch of each. The
  user chose four new permissions, cookie access limited to the origins in the controller's tabs, and input that never
  takes focus. The user asked for shipped Janet helpers so the event loop is not verbose.
- 2026-11-11: Placing page events under browser read, page settings under browser navigation, and find under browser
  read were best guesses in the outline. The user approved the outline that listed them.
- 2026-11-11: UTERM-005 "Control" says "No command evaluates script in a page." It gets a "Superseded in part by
  UTERM-019" marker when this proposal is accepted, not while it is a draft.
- 2026-11-11: ADR check: no conflicts and no supersessions. ADR-02, ADR-03, ADR-04, ADR-05, ADR-08, and ADR-09 shape
  the settled decisions above. The capability model is a possible ADR candidate, to raise only if the inspector-bridge
  proposal makes it span every applet.
- 2026-11-11: Review start: 6 milestones, 10 settled decisions, 5 risks, no `**Live after:**` lines or row gates; out of
  scope: the private-API surface, which belongs to the inspector-bridge proposal. Proposal at commit `Draft browser
  automation for controllers`. The user asked for an autonomous review of the 9 open questions.
- 2026-11-11: Frames: a per-document frame ID uniterm assigns from WebKit's own frame info, with an origin check at use
  and a frame-appeared event. Main frame only is the fallback if M3's first check fails. (autonomous)
- 2026-11-11: Widened browser read and browser navigation: version 2 meanings carried by the descriptor format, find
  under browser capture, dialog and script events under browser script. This amends the "Permissions" placement the
  user approved in the outline. That text put all page events and find under browser read. The review found that find
  and dialog events reveal page text. (autonomous)
- 2026-11-11: Commands that wait: next-events alone waits, through a deferred applet reply. Run-script returns a
  handle, and its result sits in a per-handle slot outside the event buffer. Event kinds are gated by permission. This
  amends "Page JavaScript", which had run-script reply with the promise's value. It changes the shared applet
  contract, so UTERM-001 and UTERM-004 join Impacts. (autonomous)
- 2026-11-11: Capability names and the unavailable error: a record keyed by capability, append-only feature names,
  and `unsupported-capability` on wire `unsupported`, tied to membership in the set. The names follow these rules, not
  `uniterm/api-version`, which the Risks entry and UTERM-020's said before. (autonomous, judge)
- 2026-11-11: Permission descriptor format: format 2 with a required version per permission, each (kind, version)
  with one meaning and a coverage rule. M8's two kinds enter at version 1 in format 2. This amends UTERM-004 "Verified
  artifact and run binding" and the descriptor's "one meaning per format" rule. (autonomous)
- 2026-11-11: Content world: an isolated controller world by default, the page world on request, chosen from two
  values so no script can reach uniterm's own worlds. (autonomous)
- 2026-11-11: Buffer size and event contents: bounded by count and bytes per tab and per run, every event fits one
  reply, long fields cut with a flag, hidden kinds never stored. (autonomous)
- 2026-11-11: Large results: chunked reads under a handle, with byte caps per result and per run. Snapshot, PDF, find,
  and cookie calls finish later in WebKit, so they reply with handles too. This amends "Commands that wait", which named
  run-script alone. (autonomous)
- 2026-11-11: An unanswered dialog: it shows to the user as today, the script may answer first, and the first answer
  wins. A controller tab's dialog never takes keyboard focus. A detached pane holds back only the user's view, which
  amends "Dialogs in controller tabs". (autonomous)
- 2026-11-11: Injection lifetime: until removed, run end, or revocation. One per-tab owner of the user-script list,
  and a rebuild during a live run reinstalls the controller's injections. The owner fixes an existing bug: the
  unsent-input tracker's removal wipes the media-capture script today. (autonomous, addition)
- 2026-11-11: What a run leaves in its tabs: reload every scripted document at run end or revocation, except one
  holding the user's own input. That tab keeps a marker with a reload offer. Scripted means touched by run-script,
  loaded under an injection, or opened by a scripted document. (autonomous)
- 2026-11-11: Full-page snapshot: `takeSnapshot` over the content size, proved in M4, with a rasterized PDF as the
  fallback. No scroll-and-stitch. (autonomous)
- 2026-11-11: Helper names: a built-in `uniterm/browser` module under `uniterm/api-version`, with an explicit reader
  that fixes its start cursor and carries the caller's schema version. `wait-for`, `each-event`, `await-result`, and
  `capabilities` all take deadlines or stop rules, route dialogs to a handler or raise them, and report drops one way.
  This amends UTERM-003's "one Janet module" line. (autonomous)
- 2026-11-11: Coherence review fixes: a frame's check at use compares a per-document token kept in the uniterm
  world, not only its origin, and frame listing needs browser read or browser script. "Frames" said origin only.
  Browser input's review text names the powers user activation unlocks, such as clipboard writes and pop-ups. Format
  2 versions every permission. An exec driver skew statement joins "Permission descriptor format". The cookie risk
  says that cookies with navigation reach every site. (autonomous)
- 2026-11-11: Reach of the run-end cleanup: scripted tabs are rebuilt, not reloaded. A post-result page is exempt
  only when the user's real input reached the tab. Service worker registrations new since run start are removed from
  scripted sites. The removal touches the shared website data store. (autonomous, addition)
- 2026-11-11: Who builds descriptor format 2: UTERM-004 defines it in place and UTERM-005 M8 builds it, with M1 adding
  kinds. Both edits to accepted proposals wait for the user. (autonomous, addition)
- 2026-11-11: Result encoding: a byte type carries every chunk, with ScriptWire at version 9. JavaScript results are
  Janet data notation for Janet callers and JSON for exec drivers, with a fixed value mapping and serializer-enforced
  bounds. Exec drivers do command browser members of groups they own, so the review kept the exec skew statement.
  (autonomous)
- 2026-11-11: Re-check fixes: the frame token lives in the controller world, so a controller-world run-script checks
  it in the same call. A page-world run checks the origin only. Frame listing needs browser read version 2 or browser
  script. The run-end rebuild waits only for a dialog and shows the marker meanwhile, and answers other questions no.
  (autonomous)
- 2026-11-11: Final re-check fixes, not re-checked since the proposal loop's three passes were spent: the frame
  reporter runs in the controller world, and "Content world" no longer lists it among uniterm's own worlds. The
  stale-ID promise covers controller-world runs. A page-world run checks the origin only, and an opaque origin never
  matches. (autonomous)
- 2026-11-11: Format number conflict: uncommitted UTERM-004 M6 work in the working tree makes descriptor format 2
  add the clipboard and host launch kinds, with no per-permission version. "Permission descriptor format" and "Who
  builds descriptor format 2" assume format 2 is the versioned one. Both are provisional until the user chooses how
  the two fit. (autonomous, provisional)
- 2026-11-11: Review gate: kept every decision. The user chose that UTERM-004 M6's format 2, in progress, adopts the
  per-permission version before it lands, so M6 builds format 2 and M8 adds its two kinds to it. This settles the
  provisional format entries. The user asked for the UTERM-004, UTERM-005, UTERM-020, and queue edits in their own
  commit.
- 2026-11-11: ADR candidate (cuts across the system): a deferred applet reply never hides an effect. Written as
  ADR-11.
- 2026-11-11: ADR candidate (hard to reverse): capability names are append-only and never change meaning. Declined:
  the set is browser-only, and this proposal holds the rule.
- 2026-11-11: ADR candidate (cuts across the system): revocation ends the code a controller left in content, not only
  its commands. Declined: it rests on the run-end cleanup addition, and its final fixes went unchecked.
- 2026-11-11: ADR candidate (hard to reverse): descriptor permissions carry a version, and each (kind, version) has one
  meaning. Waits on UTERM-004 M6 landing format 2 with per-permission versions.
- 2026-11-11: Accepted by the user after the review gate. UTERM-005 "Control" gets its "Superseded in part by
  UTERM-019" marker now.
- 2026-11-11: Risk review: nine risks added from the coherence review. Format 2 as a one-way door, unselected tabs,
  the frame and snapshot spikes, input attribution, the exec base64 contract, and UTERM-020's staleness are mitigated.
  Code outliving the run through site storage, trusted input's activation powers, and the 64-name ceiling are
  accepted, each for the reason in its entry. None is high likelihood and high impact. (autonomous)
- 2026-11-11: The UTERM-004 edit the user asked for at the gate went to UTERM-004 M6's run instead. That session owns
  the file and has uncommitted edits in "Verified artifact and run binding". It agreed to define format 2 with the
  rules in "Permission descriptor format". M1's format checks moved to M6.
- 2026-11-11: Correction: "Result encoding" said the exec protocol stays at version 2. It is at version 3 today, and
  the change does not move it.
- 2026-11-15: Amended "Commands that wait". The text said the applet contract gains a pending reply, and that only
  next-events uses it in this proposal. UTERM-007 M5 built the pending reply for the text viewer's wait command, as
  ADR-11 requires. It carries a `mayWait` marker on a schema entry, which dispatch enforces, a second authority check
  before the reply goes out, failure on any control change of the pane as well as on revocation, run end, and close,
  and a cap of 64 pending replies for each window. M2 reuses it and adds its own marked command. (work-queue best
  guess)
- 2026-11-15: Amended "Capability names and the unavailable error" (the skew bullet and its rationale) and "Result
  encoding" (the skew bullet), and corrected Impacts and the "Helper names" rationale. UTERM-007 M5 changed what they
  rely on. The text said the applet contract gains a pending reply, that a command schema version matches exactly and
  new commands and reply keys leave it alone, that ScriptWire moves to version 9, and that the exec protocol stays
  where it is. The pending reply exists. A schema version is now a major and a minor, a new command or reply key
  bumps the minor, and a controller with the same major and a minor up to the applet's is accepted. ScriptWire is at
  version 12 and the exec protocol at 4, so this proposal's own bump starts from there and the exec protocol does not
  move. This changes nothing this proposal decided about the byte type or the helpers. (work-queue best guess)
- 2026-11-21: Amended "Trusted input", "An unanswered dialog", "What a run leaves in its tabs", the key-event risk,
  and the M3 and M6 checks. ADR-12 was retracted on 2026-11-20, and UTERM-037 applied that to the browser's remote
  commands. A program's operation is the same operation as the user's, and it behaves the same way. "Trusted input"
  said "synthesized input never takes keyboard focus", sent input only to a tab in a pane without key focus, and
  returned a structured error for a key-focused pane. Synthesized input now behaves as the user's does. A click moves
  focus as the user's click does, and keys go to that tab. Synthesized keys still never reach window keys or the app
  menu, which is an authority rule under ADR-14. "An unanswered dialog" said a controller tab's dialog never moves
  keyboard focus. It takes focus as any tab's dialog does. M6 said a synthesized mouse-up never counts as a user click
  for uniterm's gates on downloads, pop-ups, and links to other apps. It counts, as UTERM-037 gives a controller's
  tab the same download and handoff rules as any tab. The rationale for the run-end rebuild said a reload would
  discard unsent input against UTERM-005. The user's reload never reads unsent input. Only close, quit, and hang
  recovery do. This overrides the 2026-11-11 entries that record "input that never takes focus" and a dialog that
  "never takes keyboard focus". Those stay as history. (work-queue best guess)

- 2026-11-21: The user decided two more points, following ADR-12's retraction. A program's operation is the same
  operation as the user's, and only authority, per ADR-14, stays separate.
  First, "What a run leaves in its tabs" counted only text the user typed as a draft that spares a tab from the
  run-end rebuild. Text only the controller typed did not block a rebuild. Now unsent input counts the same from either
  source. A tab holding it is spared and keeps its marker until its scripted history entry is gone. The user accepted
  the cost. Most automation fills forms, so fewer tabs are rebuilt at run end, and they keep a marker instead. The M3
  rebuild checks match. The post-result exemption still depends on the user's real input, so input attribution stays
  for that case, and its risk is narrowed to it.
  Second, "Trusted input" said keys go to the tab a click focused, and the key-event risk said WebKit might refuse keys
  to a web view that is not first responder. Now a key press sent to an unfocused tab of the controller first focuses
  that tab, as the user's click would, and then goes to it. This matches the user's own path, since the user can type
  only into a focused tab. The risk is resolved by that rule and narrowed to a focus move that fails. M6's first check,
  which sent keyboard input back to design on failure, is dropped, and M6 gains the focus-first check. Synthesized keys
  still never reach window keys or the app menu, which is authority.
- 2026-11-21: "Trusted input" and "Reach of the run-end cleanup" now cite ADR-15 for their carve-outs. Window keys
  stay out of reach as authority. The run-end rebuild is uniterm's own work when a permission ends. Neither rule
  changes meaning.
- 2026-11-21: The user ruled on the post-result exemption. Amended "What a run leaves in its tabs", "Reach of the run-end
  cleanup", the input-attribution risk, and the M3 checks. A form a controller fills and submits is treated as if the
  user had done it. Under ADR-15, uniterm's own run-end work still treats what the program left the way it treats what
  the user left. A post-result page is spared from the rebuild whoever caused the post, and keeps its marker until its
  scripted history entry is gone. Before, only a post-result page the user's real input reached was spared, and
  uniterm noted real key and mouse events to tell the two apart. That attribution is gone, and the "Input attribution
  may be unreliable" risk with it. The same entry's earlier line that kept attribution for this case no longer holds.
  The user accepted the cost. More tabs keep a page the controller scripted, behind the marker, instead of being
  rebuilt.
- 2026-11-21: Amended "What a run leaves in its tabs", its risk "More scripted tabs keep a marker instead of a
  rebuild", and its M3 check, from UTERM-042's review. The user chose one mouse path for a tab's actions, the tab's
  right-click menu, so a click on the run-end marker does nothing. The text said "The marker offers a rebuild". The
  rebuild is now offered in the tab's menu under the marker's meaning, and as a palette command.
- 2026-11-21: Added UTERM-041 M1 and UTERM-042 M2 to Dependencies, for M3. UTERM-041's Impacts already said M3 waits
  on UTERM-041 M1, but this list left it out. UTERM-042 M2 builds the only way to choose "Rebuild Tab". Without it, M3
  would ship the run-end marker with no way to rebuild the tab.
- 2026-11-21: Scheduled as M1-M2, M3, and M4-M6 in queue.md. M3 is its own row because it waits on UTERM-041 M1 and
  UTERM-042 M2.
- 2026-11-22: (autonomous, addition) From UTERM-055's review. "Result encoding" said the exec wire carries chunk bytes
  as a base64 string and named no key for it. M3 ships that first, so an implementer would have picked a permanent key.
  UTERM-055 "The frames' fields" names the result keys `data` and `offset`, and M3 gained a check for them. Impacts
  gained a UTERM-055 line.
- 2026-11-23: From the triage of 20261122-exec-browser-read-result-burst-ends-driver. The user chose that an exec
  read-result reply waits until the outbound queue has room, by UTERM-055's capture hold, over a `busy` refusal at a
  full queue and a documented bound. Added "How the app bounds browser reads in flight", a Risks entry, and M3 checks
  for the hold.
- 2026-11-23: (autonomous) Mechanisms under the user's choice. M3 builds the hold, since the queue puts UTERM-055 M1
  after M3, and the option offered had M3 wait on UTERM-055 M1. The exec chunk ceiling is UTERM-055's 512 KiB, so one
  ceiling sizes the held count. One count per driver covers both result pools, so a driver that sends every read for
  all its handles is never refused. UTERM-055 M1 raises it for capture reads.
- 2026-11-23: From UTERM-056's acceptance. "Result encoding" said "a mismatch is refused at the hello in either direction".
  That holds only for the command's own messages.
- 2026-11-27: The user retired the `detach` and `reattach` lifecycle events, and ADR-05 is amended to match. No pane is
  ever detached, so every detached-pane case here is gone. The cases for a tab that is not selected stay.
  - Amended "Dialogs in controller tabs". It said "A detached pane holds back the user's view of its dialogs until
    reattach, per ADR-05." A tab that is not selected holds back the user's view now, as the browser's dialogs already
    do.
  - Amended "An unanswered dialog". It said "The dialog appears when its tab is selected and its pane attached", and "A
    detached pane holds back only the user's view, per ADR-05. A script may answer a dialog in a detached pane".
  - Amended two risks. One said a focus move fails "such as in a detached pane". The other was titled "Unselected or
    detached tabs may not render or take input".
  - Amended M3. Its check said "A detached pane holds the user's view of its dialog until reattach, and the script can
    answer it meanwhile". It now checks the same for a tab that is not selected.
  - Amended M4 and M6. Their checks said "an unselected tab or a tab in a detached pane".
- 2026-11-27: From UTERM-063. The browser schema is at 0.0 and ScriptWire and the exec protocol are at 0, and none
  bumps. This proposal's changes to them land in place, after UTERM-063 M2, and an older program's message is read
  with its old meaning or refused by name.
  - Amended the Impacts lines for UTERM-005, UTERM-004, and UTERM-003. They said permission versions, "descriptor format
    2", and "ScriptWire takes the next version after the one it is at when this lands. It is 12 after UTERM-007 M5."
  - Amended "Capability names and the unavailable error". Its skew bullet said "the schema version is a major and a
    minor, per UTERM-007 M5. New commands and new reply keys bump the minor, never the major." The rule from schema 1.0
    is unchanged.
  - Amended "Result encoding". Its skew bullet said "ScriptWire takes the next version after the one it is at when this
    lands. It is at 12 after UTERM-007 M5", and that the exec protocol "stays at 4 unless another change moves it".
  - Amended the frames check in the milestone checks. It said "browser read version 2".
  - Two decisions are the user's and were first left as written: "Widened browser read and browser navigation" and
    "Permission descriptor format". UTERM-063 replaces permission versions with internal editions and a descriptor that
    names a kind alone. The next entry rewrites both.
  - The two `**Decided by:**` lines read the user's choice from this log: the review gate of 2026-11-11 kept every
    decision, and chose that format 2 versions every permission.

- 2026-11-27: The user confirmed that UTERM-063 is correct where it meets this proposal. "Widened browser read and
  browser navigation" and "Permission descriptor format" now follow UTERM-063's "Permissions carry no version", and
  their Pending override lines are removed. The first said before: "browser read and browser navigation get version 2
  meanings. Each permission in the descriptor carries its version, and an approval under version 1 covers only UTERM-005
  M8's commands." The second said before: "descriptor format 2 adds a required `version` on every permission,
  `pane-control` and `capability` included. Each build knows a fixed set of (kind, version) pairs, each with one
  meaning, one review text, and the versions it covers."
- 2026-11-27: Brought every passage in line with UTERM-063 at the user's direction. The goal is to freeze external
  versions at 0, so nothing here bumps one. Each rewritten passage carries the Amended 2026-11-27 marker, and the
  `**Decided by:**` lines of the two rewritten decisions read `user, 2026-11-27`. What the passages said before:
  - "Permissions", fourth bullet: "Navigation and frame events fall under browser read version 2, since they carry URLs.
    User agent, zoom, and print-media emulation fall under browser navigation version 2." It now says the two grow and
    an earlier approval is asked again.
  - "Frames": list-frames and frame-appeared "need browser read version 2 or browser script". They now say "browser
    read or browser script".
  - "Widened browser read and browser navigation": its sixth bullet said "Each permission has one meaning in a build".
    Its Rationale said "UTERM-004 already compares a permission's semantic version against the approval, and the
    version works in either build order", and "the version-2 meanings". It now names the internal edition and the grown
    meanings.
  - "Permission descriptor format": its bullets said "Format 1 descriptors keep working with format 1's two kinds", "A
    browser read at version 1 hides only the events version 2 adds", and "Skew: a build without M6 refuses format 2 at
    load. A build that lacks a kind or version refuses it at load. A newer app reads older formats and versions with
    their own meanings." Its Rationale spoke of "a per-format table of meaning versions", "no further format bump", and
    "each (kind, version) has one meaning". All are rewritten around a descriptor that names each kind alone, at format
    0, with an internal edition per kind.
  - "Who builds descriptor format 2" is now "Who builds the permission descriptor rules". It said "format 2 is defined
    in its owner, UTERM-004 ... UTERM-004 M6 builds it ... UTERM-005 M8 adds its two kinds at version 1", with "a
    version on every permission, the (kind, version) table, the refusal rules, and reading format 1". It now says
    UTERM-004 holds the rules at format 0 and each kind is added by name.
  - "Capability names and the unavailable error": "None of this bumps the browser command schema's major version" now
    says the schema stays at 0.0. The line on bumping the minor now starts after the maintainers declare 1.0.
  - "How the app bounds browser reads in flight": it said "a member command at version 4" and "No meaning a version 4
    driver already relies on changes, as ADR-13 asks". It now says the exec wire is at 0 and nothing bumps.
  - Risks: "Descriptor format 2 is a one-way door" became a risk on rules held by no accepted document. The result
    chunk risk said chunks "follow the browser command schema's append-only rule", and now says the schema's rules at
    0.0.
  - "Helper names": `(browser/events pane tab schema-version)` took the caller's browser schema version, and every
    helper call sent it. Its Rationale said that pinning the build's schema version inside the helpers "would bypass the
    version check". The schema is frozen at 0.0, so that check can refuse nothing. The helper now takes no version. A
    changed event shape takes a new event name, and the old name is retired and refused by name.
  - "Permissions", skew bullet: "An older app reading a newer policy file authorizes nothing". It now says the older
    app grants nothing from an entry it cannot read and every other approval keeps working, per UTERM-067.
  - The risk on descriptor rules said "a signed package may need signing again". UTERM-063 does not say so, and the
    sentence is removed.
  - M1: it said "A controller holding only browser read and browser navigation at version 1", "join format 2 as
    UTERM-004 M6 builds it. An unknown version of them refuses the whole descriptor at load", and "Browser script with
    browser read at version 1 still runs run-script". M2's list-frames check said "browser read at its widened edition".
- 2026-11-28: Amended M3. The check that "Rebuild Tab" asks the existing unsent-input question moved here from
  UTERM-042 M2, whose menu and palette command now call `performMarkerAction` and nothing more. A test applet
  cannot hold unsent input, and the rebuild is this milestone's to implement. M3's marker note about the rebuild
  going through the question had no matching check. It has one now. (autonomous)
- 2026-11-28: From UTERM-054, which the user accepted. The user kept its amendment of this proposal on 2026-11-22, so
  this entry carries it out. One pane capture power covers every applet, and this proposal has no browser capture kind.
  The edit to the two decisions marked `**Decided by:** user, 2026-11-27` changes only their capture parts.
  Their version and edition content is as the 2026-11-27 entries left it. (autonomous)
  - Amended "Permissions". It said "four new typed permissions", and "Browser capture covers snapshots, PDF output, and
    find in page." It now says three, and that the pane capture power covers PDF output and find in page, per UTERM-054.
  - Amended "Widened browser read and browser navigation". It said "Find in page moves to browser capture", and
    "Browser capture covers find in page, beside snapshots and PDF output." It now names the pane capture power.
    The user decided this one on 2026-11-27, and the user kept UTERM-054's amendment on 2026-11-22.
  - Amended "Commands that wait". It said "next-events is the only command that waits", and "Snapshot, PDF output, find
    in page, and cookie reads and writes follow the same pattern". Next-events is the only applet command that waits.
    UTERM-054's capture is a host ScriptWire call with a held reply, and it is a second wait.
    The snapshot left the list.
  - Amended "Capability names and the unavailable error". Its names included `:browser/snapshot`. It is gone, since the
    host capture takes the viewport and the full page. The skew bullet keeps its 2026-11-27 marker.
  - Amended "Permission descriptor format". It said "This proposal adds browser script, browser input, browser cookies,
    and browser capture as new permission names". It now adds three, and UTERM-054 adds the pane capture power. The
    user decided this one on 2026-11-27, and the user kept UTERM-054's amendment on 2026-11-22.
  - Amended "Who builds the permission descriptor rules". It said M1 adds "the four new names", including browser
    capture. M1 adds three, and adds `pane-capture` unless UTERM-054 M5 added it first.
  - Amended "Large results". It listed snapshot among the commands that reply with a handle. A snapshot is UTERM-054's
    host capture, with its own handle.
  - Amended "Full-page snapshot". It said M4's first check proves the route. UTERM-054 M2 builds and proves it, and
    this proposal reuses nothing it builds. Its scroll-and-stitch line said "the capture permission".
  - Amended the UTERM-004 Impacts line, which said "four new permission kinds". Added the UTERM-054 Impacts line.
  - Amended the risks on unselected tabs and on off-screen paint. They named snapshots and M4's first check.
  - Amended M1, M3, and M4. M1 said "browser capture" was a typed permission, and the descriptor took "four" names. M3
    counted snapshot handles toward the per-tab cap. M4 had a snapshot check, a full-page render check, a clamp check, a
    snapshot-of-an-unselected-tab check, and "Image and PDF encoding". The snapshot, full-page, and clamp checks
    moved to UTERM-054 M2. M4 keeps PDF output and find in page, and checks that they need the pane capture power.
  - PDF output, find in page, and cookie results keep their own browser read-result, since they are applet results
    read under a per-tab handle. Exec drivers' browser snapshot moves to UTERM-055.

- 2026-11-28: From UTERM-054 M2, which proved the full-page route. (autonomous)
  - Amended "Full-page snapshot". It said "a full-page snapshot uses `takeSnapshot` with a rect covering the content
    size. UTERM-054 M2 proves it. If WebKit leaves the off-screen part blank, a full-page image comes from
    rasterizing `createPDF` output instead." A spike on macOS 26 showed `takeSnapshot` leaves it blank, so the PDF is
    the route. Its rationale said "both routes produce a full-page image". The content-size bullet said "read in the
    isolated controller world". UTERM-054's capture reads it in its own `uniterm.capture` world.
  - Amended the off-screen paint risk. It said a failure "falls back to the main frame, or to rasterized PDF output".
    The paint question is answered, so only the held frame keeps a fallback.

- 2026-11-29: From M1. (autonomous)
  - Amended "Capability names and the unavailable error". The bullet said "Any caller that may command the pane may call
    the capabilities command. It needs no browser permission." It did not say whether the command names a pane or a
    tab. It now says the pane, since a tab command needs an owned tab and a script asks before it opens one. This is a
    choice the text left open, not a change of meaning.
  - M1 builds the `uniterm/browser` module with `capabilities` alone, so its check on the shipped helpers has something
    to test. "Helper names" lists the whole module, and M2 adds the rest. Nothing in the text changed.
  - Shared dispatch checks a command's capability after its permission. A caller with no power gets
    `permission-missing`, never `unsupported-capability`, so the second answer reveals nothing about the build to a caller
    that may not use the command. (autonomous, addition)
  - A permission held at an edition other than the build's holds no command power. Before, the window mapped a held
    permission to a command power by its kind name alone. Every held permission comes from a run admitted at the current
    edition, so no run reaches this today. It makes a stale permission hold nothing at the command boundary, and not
    only at the approval. (autonomous, addition)
  - Honored "Widened browser read and browser navigation", which the user decided on 2026-11-27 and which says "Each
    build's review text describes only what that build grants". M1's first build had named parts that no milestone had
    built, and moved browser read and browser navigation to edition 1. Every kind now stays at edition 0 in M1, and
    the text of browser read and browser navigation names only what each grants now. The decision's text
    is unchanged. A `**Pending override:**` line beside it recommends the other reading: a kind means what the running
    build's edition says, and a sheet names what the approval covers from now on, even where the build cannot act on it
    yet, which avoids a re-ask at M2 to M4. The user has not answered. (autonomous)
  - Amended M1's check "Browser script, browser input, and browser cookies are typed permissions with review text. The
    pane capture power joins the descriptor by name with its review text, unless UTERM-054 M5 added it first, and PDF
    output and find in page need it. Its review text names them from its first edition, so an approval never gains PDF
    or find later". It now says the text names what a capture grants in this build, and that PDF output and find in page
    join it with an edition bump in M4. M4 carries the bump. (autonomous)
  - Amended M1's check "A controller holding only browser read and browser navigation as they were before this
    proposal grew them gets a structured error from every command in this proposal except capabilities". M1 grows
    neither kind, so "as they were before" named nothing. It now says such a controller gets a structured error from a
    command that needs another power, and that a permission held at another edition holds no power. (autonomous)
  - Amended M1's check "Browser read and browser navigation grow, and an approval made before that asks the user again
    before it covers the new parts". M1 grows neither. Browser read moves to edition 1 in M2, with events and frames, and
    browser navigation moves to edition 1 in M4, with page settings. Each milestone gained that check. An approval made
    before each asks the user again then. (autonomous)
  - Amended "Who builds the permission descriptor rules". It said M1 "moves the editions of browser navigation and
    browser read". M2 and M4 move them when they add parts, and M4 moves the pane capture power's edition too.
    (autonomous)
  - Amended M1's check "A capabilities command returns every capability in this proposal, each reported as available".
    A script that trusts the reply sends the command next, and M1 implements none of the named features, so the reply
    would claim what nothing answers. The check says "every capability this build implements", and M1's set is empty.
    M2 to M6 each gained a check that the reply reports their names once their commands work. "A listed capability that
    cannot run now returns `failed`" is unchanged. (autonomous)
  - The import of `uniterm/browser` failed in a controller package, since the package loader resolved only the
    `uniterm` module. The loader now resolves the browser module by name, and a packaged `uniterm/browser.janet` is never
    read. The lint now reads the module's imports and counts a helper call as a sent command. M2 still owns the check
    that its helpers load before the sandbox applies. (autonomous)
  - Applied the same decision to browser script, browser input, and browser cookies, which have no command in M1. A
    first sheet that described them would let an approval made now cover the commands M3, M5, and M6 add, with no
    re-ask. Their sheets now say this build grants no command for them. M3 moves browser script to edition 1, M5 moves
    browser cookies, and M6 moves browser input, each with its full text. Amended M1's check, which said "Browser script,
    browser input, and browser cookies are typed permissions with review text", and the "Permissions" bullet, which said
    "Each permission's approval review states its meaning. Browser script says a script can read and change anything
    the page shows, signed in as the user. Browser cookies says it returns session cookies, including HttpOnly ones."
    The Pending override line notes that its reading would cover these kinds too. (autonomous)
  - Applied the same decision to pane capture, which no command grants in M1. UTERM-054 builds the capture calls and M4
    here builds PDF output and find. Its sheet now says this build grants nothing for it, at edition 0. UTERM-054 M5
    moves it to edition 1 with the capture text, and M4 here moves it to edition 2 with PDF output and find in page, so
    each move asks again. Amended M1's check, which said "The pane capture power joins the descriptor by name with
    review text that names what a capture grants in this build, unless UTERM-054 M5 added it first. PDF output and find
    in page need it, and join its text with an edition bump in M4", and M4's check, which said "pane capture moves to
    edition 1 with PDF output and find in page". The Pending override line notes that its reading covers pane capture
    too. (autonomous)
  - The permission rule behind these edits is ADR-14 P10: a change in a permission's meaning cannot widen an existing
    approval, so a kind's edition moves when its meaning grows.

- 2026-11-29: From M2. (autonomous)
  - Amended "Page events". Its next-events bullet said "A next-events command takes a tab, a cursor, and a timeout. It
    replies when events past the cursor exist or the timeout passes. The reply carries the events, the new cursor, and
    how many events were dropped since the cursor." The text left open how a reader finds its start. With no cursor the
    command now answers at once with the newest position and no events, and every reply names the kinds the caller may
    see, so a helper can fail on a hidden kind. (autonomous, addition)
  - Amended "Frames". Its bullets said "A document-start script in the controller world runs in every frame and
    reports in", and "A frame-appeared event carries the ID, the frame's origin, and its parent's ID." They named no
    way to know a parent. WebKit's frame object has none. Each subframe's reporter posts a link nonce to its parent
    window, the parent accepts it only from one of its own direct child windows, and uniterm joins the two reports. A
    child may send eight. Review found that the first version, which took any message and capped the parent's total at
    2048, let one child fill the parent's room and let a page relay a nonce to name another frame as the parent. A
    subframe whose parent never reports is never announced. The main frame is announced too. A restored page
    announces again on `pageshow`. The reporter now goes on a tab when a controller first owns it, where the text said
    "every frame" of any tab. The token never leaves the controller world. (autonomous)
  - Amended "Widened browser read and browser navigation" by a `**Pending override:**` line only. The decision says
    browser script unlocks frame events and list-frames, and covers dialog events. Its edition 0 sheet says this build
    grants it nothing, so the window gives it no power, and the user's rule that each build's sheet describes only what
    it grants decides that. The decision's text is unchanged. (autonomous)
  - Amended "Page events" again. Its next-events bullet gained that the dropped count covers only kinds the caller may
    see, and that open answers with the buffer's starting cursor, since a tab's own first load could not be read
    otherwise. The text said "how many events were dropped since the cursor". A hidden event is not the caller's loss.
    The helper takes `:cursor` for it, and the other choice, a reader on a fresh tab that starts at its first event,
    would be hidden state per tab that "Helper names" rules out. (autonomous, addition)
  - Amended "Buffer size and event contents" again. Its bullet said "The buffer stores only the event kinds the run's
    permissions cover." Only a power that stands for the whole run counts now, since a power allowed once for one
    command would otherwise start a standing record of the tab's addresses. Bytes count at the worst encoded size, and
    a cut falls on a character boundary. (autonomous)
  - Amended "Injection lifetime". Its bullet said the list holds "uniterm's media-capture, unsent-input, and
    frame-reporting scripts first". The frame-reporting script is in it once a controller owns the tab.
    (autonomous)
  - Amended "Commands that wait". It said "The dispatcher caps pending replies at 64 per window." It now adds 16 for one
    grant, since the check says one caller cannot fill the room and starve another. (autonomous)
  - Amended "Buffer size and event contents". It said "The exact numbers are set in M2." The numbers are in the decision.
    The address cap sits under a script string's 4096 bytes, so the applet cuts it and sets the flag. (autonomous)
  - Amended "Helper names". Its wait bullet said "Every wait has a deadline, and loops next-events under its maximum
    timeout." It now says deadlines are milliseconds, kinds are strings, the failures are structs with five kinds, and
    how each-event stops. `await-result` stays in M3. (autonomous)
  - Amended "Permissions" and the edition checks of M3, M5, and M6. The text said a kind's review "says it grants
    nothing in that build" until its milestone. A kind whose sheet says that now holds no command power either, so the
    sheet stays true where an applet's own table already names the kind. Browser script reads dialog and frame events in
    the applet's table, and the window gives it no power until M3. Each of M3, M5, and M6 gains the line that its kind
    starts to hold power. UTERM-054 M5 owes the same for pane capture, and was amended in the same commit.
    (autonomous, addition)
  - Amended M2. It gained the check that a run holding only browser script gets no events or frames in this build. No
    check was weakened.
  - Honored "Widened browser read and browser navigation", which the user decided. Browser read moved to edition 1 in
    this milestone, with a sheet that names what it grants now. The Pending override on that decision still stands, and
    this build follows the decision's text.

- 2026-11-29: From M3. (autonomous)
  - Amended "Frames". Its bullet said "Controller code can post a report too, but WebKit attributes it to the frame it
    came from, so it can change only that frame's own token." A frame object has no identity across messages, and
    controller-world code in a same-origin frame can read another frame's token, so the attribution does not stop it
    from retiring that frame. Each reporter now keeps a secret in its own closure, and a report that retires a frame or
    links a child must carry it. (autonomous)
  - Amended "Result encoding". The mapping bullet gained that `undefined` is null, that a field holding `undefined`, a
    function, or a symbol is left out, that a lone surrogate is U+FFFD, and that a function, a symbol, a big integer, a
    DOM node, and a cyclic object are refused. A spike showed that WebKit's own conversion of a cyclic result crashes the
    app, so the script's body runs in a wrapper that copies the result into JSON text first, with builtins captured
    before any page script. The bullet on `await-result` said "a
    parser that requires exactly one complete form", and the Rationale named core `parse`. Core `parse` returns the
    first form of a longer text, so the helper uses the parser object and checks its state. Janet's reader drops the sign
    of a negative zero, which the proposal now says. (autonomous, addition)
  - Withdrew an earlier amendment of "Helper names" and M3's check "`await-result` discards its handle on success, on
    error, and on interrupt". The first M3 pass said an interrupt cannot discard, since Janet pauses an interrupted
    fiber and runs no cleanup. The shim can: it sends the discard itself when an interrupt is waiting after a call.
    Both texts are back as they were. The mechanism guards only the handles the current form made through the
    `run-script` helper, so a handle a script holds by name from an earlier form is never freed. (autonomous)
  - Amended "Reach of the run-end cleanup". It said the run's end removes registrations from sites that had none. The
    first pass read the store twice and removed every site outside a keep set, so a site that registered between the
    reads went too, and it took the scripted sites from the tab's host at script start. The end now reads once and
    removes exactly those records, the scripted sites are the host of every document a scripted tab loads, and the
    removal has a five second bound, past which it is logged as not done. (autonomous)
  - Amended "Dialogs in controller tabs". It said a dialog opening appears as a page event. A dialog the browser
    dismissed at once now carries `answered`, so a script knows answering it is an error. The card says a controller
    drives the tab when the tab's run holds browser script. (autonomous, addition)
  - Amended "Page events". The list of events named no event for a finished script. M3 adds `script-finished`, with the
    handle, the result's byte size, and whether it ended in an error. Browser script gates it. (autonomous, addition)
  - Amended M2's check "A run holding only browser script, whose review text says this build grants nothing, gets no
    events or frames from the window". M3 moves browser script to edition 1 with command power, so the check no longer
    holds. The M2 test of it is replaced by a test that browser script alone sees the dialog and frame events and the
    frame list, and a test that an older browser read edition sees neither. No check was weakened. (autonomous)
  - Honored "Widened browser read and browser navigation", which the user decided. Browser script moved to edition 1
    in this milestone, with a sheet that names what it grants now, so an approval made at edition 0 asks again. The
    Pending override lines on that decision stand. The second names M3 as the milestone where browser script unlocks
    the dialog and frame events and the frame list, and this build does that. (autonomous)
  - Choices the text left open. Read-result answers a chunk as `data` and `offset`, a pending handle as `pending`, and
    a failed one as `error`, with the end of a result an empty chunk. The per-tab handle cap is 16, the per-result cap
    16 MiB, and the per-run cap 32 MiB. A chunk is 48 KiB for a script and 512 KiB for a driver. The exec hold keys on
    the command name `read-result`, and refuses past 80 held reads, which is the run cap over the chunk ceiling plus a
    margin of 16. The held-read threshold is 3 MiB of the 4 MiB bound. Run-script's source is at most 16 KiB, its
    arguments at most 16 KiB and 8 levels, and a tab holds 16 injections. An injection names its time and its frames,
    and takes an optional world. Answering a prompt with no text answers its default. (autonomous, addition)
  - A tab counts as scripted for the run-end rebuild when any of its documents was scripted, including one the tab has
    left, since the back-forward cache can restore it. The marker follows the main document on screen, by the token its
    reporter made. A post-result page counts as scripted for the marker, so it keeps the marker and gets it back from
    the cache. The check's "scripted history entry" is read as that document. (autonomous)
  - Amended "Content world" and added an M3 check. The text said the page world stays available on request, and said
    nothing of a document that loaded before the controller owned the tab. Such a document has no copier, and every
    page-world run on it was refused with "Load it again", which a script holding browser script but not browser
    navigation cannot do. A page-world run there now returns a primitive and refuses an object, and the message names
    the ways out. Before, such a run was refused whatever its result. Returning an object there would mean trusting
    page globals or handing WebKit a page object, so the object result stays refused. (autonomous, addition)

- 2026-11-29: From M4. (autonomous)
  - Amended M4's check "PDF encoding happens off the main thread". WebKit renders and encodes a PDF in its web content
    process and hands the finished document back, so the app has no encoding step to run elsewhere. The check now says
    that, and the app's own part is a header check and a store of the bytes. No test can show WebKit's process, so
    none pins it. (autonomous)
  - Amended "Page events". Its list of events named no event for a finished PDF or find. M4 adds `capture-finished`,
    with the handle, the command, the byte size, and whether it failed. Pane capture gates it, as "Large results" says
    each command's permission gates its event. Next-events takes pane capture too, so a controller with no read or
    script can wait for its PDF. The text said "script finished, per Commands that wait" alone. (autonomous, addition)
  - Amended "Helper names". It listed `capabilities`, `await-result`, and the event helpers. M4 adds `await-bytes`,
    `await-find`, `pdf`, `find-text`, and `page-settings`. `await-result` stays for run-script handles, and each of the
    others waits for `capture-finished`. A failure of a PDF or a find raises the new failure kind `:capture`, which the
    list of failure kinds now names. The find helper is `find-text`, since a helper named `find` would shadow a core
    function the module uses. (autonomous, addition)
  - Choices the text left open. The commands are `pdf`, `find`, and one `set-page-settings` that takes any of
    `user-agent`, `zoom`, and `print-media`, and needs at least one. Zoom runs from 0.25 to 5. A user agent is printable
    ASCII up to 512 bytes, and an empty one restores the browser's own. Find takes `text` up to 1024 bytes, and the
    flags `case-sensitive`, `backwards`, and `wraps`, which is true unless given. Its answer is `match-found`. A PDF
    takes the content size from the capture world and asks WebKit for a rect that size, since the default rect is the
    view's bounds. A page waiting on its own dialog refuses both calls, as a capture does. (autonomous, addition)
  - Find changes the page: a match is selected and scrolled to. The check asked that this be recorded, and the as built
    block records it. "Full-page snapshot" rejected scroll-and-stitch because it moves the page under the capture
    power, and find under the same power moves it too. The decision that find sits under pane capture is the user's,
    in "Widened browser read and browser navigation", so it stands. The review text names the selection and the
    scroll. (autonomous)
  - Honored "Widened browser read and browser navigation", which the user decided. Browser navigation moved to edition 1
    with page settings, and pane capture to edition 2 with PDF output and find, each with a sheet and display text that
    name only what this build grants, so an approval at an earlier edition asks again. The Pending override lines on
    that decision stand. The first would have left browser navigation at edition 0 with page settings already named in
    its sheet, so M4 would not ask again. This build follows the decision's text. (autonomous)

- 2026-11-29: From M5. (autonomous)
  - Amended M5's check "A cookie write with a parent `Domain=` attribute follows RFC 6265 domain matching, and cannot
    reach an origin the tabs have not loaded". The "Cookies" decision is the user's, and limits access to the origins in
    the controller's tabs. A cookie with a `Domain=` attribute is sent to the host's subdomains, and a parent domain's
    reaches the host's siblings, none of which a tab loaded. RFC 6265 also sends a `Domain=` equal to the host to its
    subdomains. So every write is host-only, and a write that names a domain is refused with a structured error. The
    check now says that. The decision's text is unchanged. A first build followed RFC domain matching with the system's
    public suffix list, and was replaced for this reason. Best guess, run. (autonomous)
  - Choices the text left open. The commands are `get-cookies` and `set-cookie`, each with an `origin` and not a tab's
    address, so a read needs no path. The origin must be loaded in any tab the caller opened, and the handle belongs to
    the named tab. A read does not match a path. A past expiry is refused. `same-site` takes `lax` or `strict`. The
    event is `cookies-finished`. No command removes a cookie. (autonomous, addition)
  - Amended "Page events" and "Helper names". Both listed events and helpers without the cookie ones. M5 adds
    `cookies-finished`, `get-cookies`, `set-cookie`, `await-cookies`, and the failure kind `:cookies`. (autonomous,
    addition)
  - The shared store. UTERM-005 "Website data" makes one persistent store that every browser pane shares, and the cookie
    commands act on it. A controller's write therefore reaches the user's own sessions and stays after the run. The
    proposal did not settle this. M5 leaves it as a page's own cookies are left, which "Reach of the run-end cleanup"
    accepts as a risk for other site storage, and says so in the review text. Undoing the writes at run end would need a
    record of what each write replaced and would remove cookies a page set in the same run. Best guess, run. The user may
    want a cleanup instead. (autonomous, addition)
  - Honored "Each build's review text describes only what that build grants", which the user decided. Browser cookies'
    sheet now describes only its commands, and its edition moved to 1 so an approval at edition 0 asks again. The Pending
    override lines on "Widened browser read and browser navigation" stand. (autonomous)

- 2026-11-29: From M6. (autonomous)
  - Checked who made the 2026-11-21 change to "Trusted input". Its first entry, that a click moves focus, was a
    work-queue best guess. Its second entry records the user's decision that a key press to an unfocused tab focuses it
    first, and that a program's operation is the user's, per the retraction of ADR-12 and ADR-15. The 2026-11-11 choice
    of input that never takes focus rested on ADR-12. M6 builds the current text. A click moving focus rests on the
    user's decision as ADR-15 states it, and no entry records the user choosing it alone. Best guess, run.
  - Amended M6's check "Input to an unselected tab either reaches the page or returns a structured error". It now
    returns the error and does not select the tab. Only the selected tab's web view is in a window, so an event to any
    other tab has no view to reach, and the user cannot type into one either. Selecting is the select command's job. The
    text offered either answer. (autonomous)
  - Added an M6 check that input is bounded, per ADR-14 P15. A point must lie inside the page, a click is at most three
    presses, text is at most 512 characters, and a scroll is at most 10000 points per axis. Each call is a handful of
    events, and the longest is 1024. No limit spans calls, and none was invented. Traced across time. The tab target
    limits what a call reaches (`ownedTab`), a revoke is checked again at delivery (`ControlDispatcher`, which also
    delivers a bounded number per turn), and the pane badge offers Revoke (`ControllersWindowController`). ADR-14 P15
    says a standing grant is not a bound, and none of these caps how often a script moves the keyboard. The other
    commands have the same gap. It is for the user to raise. Best guess, run. (autonomous, addition)
  - Choices the text left open. A command modifier is refused for a key press. The user's own Cmd-W and Cmd-T never
    reach a page, per ADR-04, so a program's none either, and the page-level edit keys need the menu. A control or alt
    chord reaches the page, even when uniterm reserves the chord for a window key, since it never touches the window.
    Buttons other than the left are not built. Typing is one key press per character, not an insertion, so the page
    sees key events. Events reach the web view's own handlers and are never posted. The app does not become active and
    the window does not become key. A click on a point under a dialog overlay or an error page still reaches the page,
    since the event goes to the web view directly. (autonomous, addition)
  - Honored "Each build's review text describes only what that build grants", which the user decided. Browser input's
    sheet describes only its commands, and its edition moved to 1. The Pending override lines on "Widened browser read
    and browser navigation" stand. (autonomous)

- 2026-11-29: From the row review of M4 to M6. (autonomous)
  - Added `## ADR Deviations` with ADR-14 P15, no carve-out, for the missing bound across calls. It links the bug and
    picks no fix, since the shape of a bound is the user's decision.
  - Amended M4's As built bullet on PDF size. It said no pixel clamp applies to a vector document, so a very large page
    was refused by the byte caps after WebKit wrote it. A page's script can inflate its content size, and WebKit would
    then be asked for any rect. The size is now cut to the full page image's limits first, crops to the top left as
    UTERM-054 does, and the event says `clamped`. Cutting matches that route. Refusing would have made the same page
    fail as a PDF and succeed as an image. Best guess, run. (autonomous)
  - The browser input, browser cookies, and pane capture sheets gained what a click does to downloads and links, what a
    written cookie does to the user's own tabs, and what capture with navigation reaches. The sheets name only what this
    build grants. The editions did not move, since no part joined a kind, and the text only says more of what each
    already granted. (autonomous)
  - Amended "Page events" and "Helper names" with the markers they lacked for the capture and cookie additions, and
    restored the marker date on M3 that an earlier edit moved.

- 2026-11-29: From the final review. (autonomous)
  - Removed the second `**Pending override:**` line under "Widened browser read and browser navigation", which said
    browser script unlocks no dialog event, frame event, or list-frames until M3. M3 is done and browser script holds
    those powers at edition 1, so the work now honors the decision's bullets as written and the override no longer
    applies. The decision's text and the other Pending override, which recommends the other reading of review text,
    are unchanged. The other override is still unanswered.
  - Result accounting. The run cap of 32 MiB and the 16 handles per tab were counted inside each result store, and a
    window keeps one store for captures and each browser pane keeps its own. One grant could keep a cap's worth in
    each, and again in each window. This breaks what `docs/scripting.md` says, that one program's results together are
    at most 32 MiB. The window set now owns one budget for the whole app. Each window gets it, passes it to every applet
    it hosts as the applet takes a pane, and builds its capture store on it, so a grant working in several windows
    spends one cap. The budget sums its stores, so bytes are counted per grant and handles per tab across all of them.
    A store that is gone adds nothing. The budget keys by grant, and a driver run's grant is named from its owner
    number, which each window counted alone. Two windows' drivers with one number would have shared a cap, which the
    per-window stores never did. The window set now issues the numbers from one counter. The number is on no wire, and
    the browser's own exec-driver grants are named from the pane identity, which was already app-unique. The rest of
    "Large results" is unchanged. Best guess, run. (autonomous)
  - Program capture failure notices. UTERM-054 M5 posted one as the host, whose lines the status queue never budgets.
    It is now posted under the program's own status source, the producer its own posts use. UTERM-047's per-source
    budget and label apply, and the one notice per pane per grant rule stands. The amendment is in UTERM-054's Decision
    Log. (autonomous)
- 2026-11-29: The user answered three questions the build left open.
  - The user kept "Widened browser read and browser navigation" as decided on 2026-11-27, and its Pending override is
    removed. The override recommended that a kind's sheet name its full meaning from its first edition, so approvals
    ask again less often. Each build's sheet keeps describing only what that build grants.
  - The user accepted that a find selects its match and scrolls the page, as the user's own find does.
  - The user accepted that a controller's cookie writes stay in the browser's one persistent store after the run, and
    change what the user's own tabs on that site send. The cookies sheet says so.
- 2026-11-30: Superseded in part by UTERM-020. Where this proposal gives browser input as edition 1 with commands that
  click, scroll, press a key, and type, browser input is now at edition 2. UTERM-020 M4 added `run-gesture-script` to
  the kind, which runs script with the page's user activation and needs browser script as well. The kind's review and
  policy text grew by that sentence, so an approval stored at edition 1 asks again. The kind's other meaning is
  unchanged.

- 2026-12-05: The ADR-14 P15 deviation is superseded in part by UTERM-075, which builds the bound across calls. A
  program's commands that move the keyboard, change the selection, open a tab, a pane, a layout, or a window, or ask,
  now spend a budget of turns kept for the program's source. The browser's `click`, `scroll`, `press-key`, and
  `type-text` spend the keyboard kind. `navigate` spends it too, when the load takes the keyboard. `select` spends the
  selection kind, and `open` spends the opening kind. A command past its budget is refused as `rate-limited`. The
  deviation text stays as the record of what shipped.

## References

- Findings note: `spec/reports/20261111-wkwebview-automation-vs-cdp.md`
- [ADR-02](../adr/ADR-02-pane-tree-nodes-have-stable-ids.md): no addressing by index
- [ADR-03](../adr/ADR-03-restored-state-never-runs-a-program.md): restore never runs a controller's scripts
- [ADR-04](../adr/ADR-04-uniterm-owns-key-bindings-and-terminal-config.md): synthesized keys never reach window keys
- [ADR-05](../adr/ADR-05-applet-lifecycle-events-and-applet-responses.md): applet lifecycle events
- [ADR-08](../adr/ADR-08-ui-responsiveness.md): no main-thread wait on a script or WebKit
- [ADR-09](../adr/ADR-09-control-authority-requires-authenticated-identity-and-explicit-scope.md): each power is its
  own permission
- [ADR-11](../adr/ADR-11-deferred-applet-replies-never-hide-effects.md): a deferred applet reply never hides an
  effect
- [ADR-14](../adr/ADR-14-a-controller-controls-what-it-opened.md): a controller controls what it opened
- [ADR-15](../adr/ADR-15-a-programs-operation-is-the-users.md): a program's operation is the user's; authority and
  uniterm's own run-end work are its carve-outs
