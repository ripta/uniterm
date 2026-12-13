# UTERM-018: Open in the Nearest Capable Pane

**Status:** implemented
**Created:** 2026-11-08
**Updated:** 2026-12-12

## Dependencies

- UTERM-015: the file router, its type declarations with ranks, the routed-open anchor, and the Launch Services
  sender rules this proposal builds on
- UTERM-005: the browser applet, its tabs, its one shared website data store, and M8's browser navigation
  permission, which script and controller URL opens use
- UTERM-007: the text viewer's link policy, which today hands every web link to the default browser
- UTERM-003 and UTERM-004: the host API and control powers a script or controller would open through
- UTERM-013: Reopen Closed Tab or Pane, which brings back a routed open's tab as it brings back any closed tab
- UTERM-062: viewers hold several files as tabs, so a routed open adds a tab. M3, M4, and M5 start after its M5
- ADR-02: panes are addressed by stable ID, which the walk uses to find the origin and its neighbors
- ADR-09: a script or controller opening content in a pane needs an authenticated requester and an explicit grant

## Impacts

- UTERM-015 — "How a file type maps to an applet" and the routed-pane placement: a routed file goes to the nearest
  pane that opens its type, instead of always to a new pane beside the source. Its batch rule changes: a batch works
  like a drop, so each applet's files become tabs in one pane. M6 "Terminal clicks": a Cmd-click on a web URL stops doing
  nothing, and "Who may open by terminal click" no longer refuses web URLs on remote-marked output.
- UTERM-007 — "Markdown rendering" and M1's link checks: a clicked web link goes through the walk instead of straight
  to the default browser.
- UTERM-005 — the browser gains an entry point that opens a URL as a new tab, and its non-web scheme hand-off goes
  through the same rule.
- UTERM-004 — "telling the nearest browser pane to open a page" becomes one case of this walk, under browser
  navigation. "Nearest" takes this proposal's tie rule in place of reading order, and shares the walk's metric code.
- UTERM-062 — "Every user open adds a tab" covers a routed open that lands on a pane. This proposal's routed opens
  that a program makes spend UTERM-075's opening kind, which replaced UTERM-062's rate bound. Amended 2026-12-05; see
  Decision Log.

## Summary

Every open in uniterm follows one rule. An open starts at the pane it came from and walks outward through the pane
tree to the nearest pane that can handle it. That pane opens it the way it opens anything: the browser and the viewers
add a tab. When no pane in the window can open a URL, the user chooses between letting macOS
handle it and cancelling. A file with no capable pane opens in a new pane beside the origin.

The rule covers links clicked in any applet, files from Finder and File > Open, Cmd-clicks in the terminal, and
requests from scripts and controllers.

## Motivation

A hand check of the text viewer found that a web link in a PDF opens the system browser, not uniterm's browser pane.
That was the text viewer's settled decision. It was decided for one applet, though, and every other applet that opens
something decides again. The file router makes a new pane beside the source. The browser hands non-web schemes to
other apps. The terminal leaves Cmd-click to libghostty.

The user wants one principle instead: content opens in the nearest pane that can show it. Starting at the origin
means a Cmd-click in a browser opens a tab in that same browser. A link in a document lands in the browser pane
beside it, if there is one. Nothing opens in another window the user isn't looking at.

## Design Decisions (Settled)

### One walk for every open

Every open is a request with an origin pane, a target, and a kind of open. The target is a URL or a file. The walk
checks the origin pane first. Then it checks the window's other panes in order of their distance from the origin, as
"How nearest is measured" defines it. The first pane that can open the target handles it. The walk never leaves the
window.

Each source's own filter runs before the walk. A document link still opens only `http`, `https`, and `mailto`, per
UTERM-007. A browser link still refuses `file:` and the other schemes UTERM-005 refuses. The walk never widens what a
source may open. Amended 2026-11-09; see Decision Log.

Rationale: the user stated the principle. Starting at the origin makes in-pane opens, like a browser's new tab, fall
out of the same rule. Staying in the window keeps an open from landing somewhere the user isn't looking.

### Sources

The walk covers four sources:

- Links clicked in an applet: the text viewer's PDF, RTF, Word, and Markdown links, and the browser's own new-tab
  clicks and non-web scheme hand-offs
- Files opened from Finder, the Dock, File > Open (Cmd-O), and File > Open With, including the file that Open With's
  Clear Saved Choice routes again. Each applet's pane-local Open… stays as it is: it always opens in its own pane.
- A Cmd-click on a URL or path in a terminal pane
- Open requests from Janet scripts and UTERM-004 controllers

Amended 2026-12-12; see Decision Log.

### An open with no origin pane

A Finder or Dock open and Cmd-O with no pane focused have no origin pane. The walk then starts at the focused pane of
the most recently key window, the anchor UTERM-015 already uses for routed opens.

A script or controller never takes its origin from focus. Its origin is its source pane. A program that runs in no
uniterm tab starts beside its most recently opened pane that is still open in its own window, or else at that window's
largest pane, as UTERM-069 settles. See "Scripts and controllers". Amended 2026-12-12; see Decision Log.

### What a pane does with an open

The pane interprets the open. A browser opens the URL as a new tab, after the current one, selected. A viewer adds a
tab and selects it, exactly as its own Open… does under UTERM-062 "Every user open adds a tab". Nothing the pane
showed is replaced, so nothing needs to come back. A terminal pane is never a target. A folder for the terminal opens in a new terminal pane, as "Applets whose open makes a new pane"
settles. Amended 2026-11-09 and 2026-11-26; see Decision Log.

### No capable pane

When no pane in the window can open the target, uniterm asks the user once: let macOS handle it, or cancel. Cancel
does nothing, so the user can open a suitable pane and try again. For a web link, macOS means the default browser.

This holds for URLs the user opened, except `mailto:`, which opens the mail app without asking. A file opens in a new
pane instead, by "The prompt when nothing opens a file". A
script or controller open with no capable pane fails with an error and asks nothing, unless it may make a pane. See
"Scripts and controllers". Amended 2026-11-22; see Decision Log.

### Several capable panes

When more than one pane is equally near, the walk picks one by a fixed rule and does not ask. "The tie rule" settles
which. Amended 2026-11-09; see Decision Log.

### Document links use the shared browser session

A link from a document opens in the browser's one persistent website data store, the same as any other browser tab.
Logins carry over. A clicked link therefore carries the user's cookies, the same as a link clicked in any regular browser.
Risks records where uniterm could go beyond that.

### The capability contract

Original question: how a pane says what it can open. UTERM-015 already has each applet declare the content types it
opens, with a rank. The walk also needs URL schemes, and maybe kinds of open (new tab, replace, reveal). Candidates:

- Extend `AppletTypeDeclaration` with schemes, and ask the live pane at walk time whether it can open the target now
- A per-instance query only, so a pane can decline, such as a viewer with unsaved state or a browser at its tab limit
- Both: the declaration filters, and the live pane confirms

Decision: static only. The applet type declaration gains URL schemes with ranks, beside the content types it already
declares. The walk matches the target against each pane's applet type declaration and never asks the pane. A `file:`
URL becomes a file target before it is matched.

A pane that cannot open the target right now still gets the open. It handles it the way it handles its own Open…. A
map viewer with unsaved pins asks whether to discard them, and a pane with a question up refuses with a message. The
walk never reroutes to a farther pane because of a pane's current state.

Rationale: one source of truth, testable as plain data, as UTERM-015's declaration already is. No live decline has a
caller. A map viewer's unsaved pins are already guarded by its own discard question. A user's link click never counts
toward the browser's tab limit. A routed folder makes a new terminal pane, which is placement, not capability. A live
query would also route on pane state the user cannot see. A live-only query would declare each file type twice, once
for Launch Services and Open With and once in the query, with nothing to catch the two drifting apart.

### How "nearest" is measured

Candidates: steps up the split tree to the first shared ancestor, then down; or UTERM-004's shortest edge distance
from the source pane in the normalized tree, which already ranks "the nearest browser pane". Using UTERM-004's metric
keeps one meaning of "near" in the app.

Decision: UTERM-004's metric. Distance is the shortest edge distance from the origin pane in the current normalized
pane tree, with group wrappers transparent. The metric is built once in the pane model, and UTERM-004's nearest rule
uses the same code.

Rationale: one meaning of "near" in the app, and UTERM-004 already settled "tree distance, not physical screen
distance". The shared-ancestor level ignores depth. It ranks a deep pane in a sibling subtree ahead of an adjacent
cousin. Screen geometry would give the app a second meaning of near, and its pick would change when a divider moves.

Normalization merges same-axis splits, so repeated splits to the right form one flat row in which every pane is two
edges from every other. Ties are therefore common, and "The tie rule" carries much of the weight.

### Where the walk's code lives

Candidates: a window-level router beside UTERM-015's `RoutedOpener`, which every applet reaches through a new host call;
or an injected `URLOpening` per applet that resolves through the window. UTERM-015's router already owns anchors and
placement, so the first keeps one owner.

Decision: one window-level router, grown from UTERM-015's `RoutedOpener`, owns anchors, the walk, placement, and the
hand-off to macOS. Applets reach it through a new host call. The host is bound to its pane, so the router knows the
origin, and an applet cannot claim another one. Applets stop holding a `URLOpening`. The system opener moves into the
router, behind a seam that tests replace, so tests still launch nothing.

The router's hand-off keeps the browser's rules. It names the app that will open the URL, and `mailto:` opens the mail
app without asking. A web link's "let macOS handle it" names the default browser.

Rationale: one owner for every open, which is the settled "One walk for every open". An opener injected per applet
would keep files on the router and URLs on a second seam. It also cannot know its pane, since an applet is built before
it is placed. A `URLOpening` adapter that forwards to the walk would keep the wrong contract. `URLOpening` names the
app synchronously and returns a result before any prompt is answered, and a `mailto:` link would be asked about twice.

### Scripts and controllers

ADR-09 makes each effect a separate power. Opening a URL in a browser pane loads remote content as the signed-in
user. Opening a file reads it under uniterm's privacy grants, which UTERM-015's path-reading power governs.
Candidates: a new "open" power; extend UTERM-004's pane control with navigation; or fold URL opens into UTERM-005's
existing power for program-created browser panes. A script also needs an origin pane, which may be its REPL pane or
none.

Decision: fold URL opens into UTERM-005's browser navigation as it is specified. Amended 2026-11-27 for UTERM-064: a
script or controller open never walks. It names the existing pane it wants, an identity it found with UTERM-064's find
query, or else opens a new pane by placement, as an external program's first pane does under UTERM-069. The rest of
this decision describes the walk it replaced, and holds for the panes a named open may land in: its source pane and
the groups it owns, per UTERM-004. A URL open needs browser
navigation, and reaches only browser panes the requester created. A file open needs the path-reading power for the
path, and lands only in a pane the requester may address. The path-reading power governs the read, not the target.

The walk filters by the requester's authority before it ranks by distance, as UTERM-004's nearest rule does. Its origin
is the requester's source pane. A program that runs in no uniterm tab starts beside its most recently opened pane that
is still open in its own window, or else at that window's largest pane, as UTERM-069 settles. With no capable pane it
may address, the request fails with a structured not-found error, unless the open may make a pane as described below.
It never hands off to macOS, and it asks the user only what the user's own open of that file asks. The permissions keep
UTERM-004's meanings and admission, which carry their skew rules. Amended 2026-12-12; see Decision Log.

This leaves one thing undone: a REPL script cannot open a link in the user's own browser pane beside it. Doing that
would need a new power and would reverse UTERM-005's settled conclusion that program opens reach "a program's own
browser panes, not ones the user made".

Rationale: the only candidate consistent with ADR-09, UTERM-004, and UTERM-005, and it adds no scope. Extending pane
control is what UTERM-005 rejected: a script that UTERM-003 denies network access could reach the network through a
browser pane. A new open power, or browser navigation with a widened target scope, would land a controller's open in a
pane the user made. UTERM-004 settles that geometry alone grants nothing, and its nearest rule filters by authority
first so proximity never becomes authority.

The user's own open makes a pane or hands off to macOS when no pane fits. A script's open never hands off to macOS. It
makes a pane only for a file whose winning applet never takes a file in place, such as the terminal for a folder or the
browser for a tab file, and only when the script holds pane control. The new pane goes beside the script's source
pane, as the user's goes beside the origin. Without pane control, the open fails with the not-found error. A pane
that would load a page, such as a browser pane for a tab file, also needs browser navigation, whatever the file holds,
as a seeded layout URL does under UTERM-005. Without it, the open is refused before any question or pane. That is
ADR-15's carve-out for authority, not a change in how the open behaves. Making a pane and launching another app are
powers of their own under ADR-14, and an open grants neither. Amended 2026-11-22; see Decision Log.

### The tie rule

"Several capable panes" settles that ties take a fixed pick. Which one is open: reading order, the most recently
focused, or UTERM-004's tie rule.

Decision: break ties by tree position. For each tied candidate, take the lowest split that holds both it and the
origin. A candidate whose shared split sits deeper in the tree wins, so a pane in the origin's own subtree beats a
cousin. Among candidates that share the same split, the one whose child index there is closest to the origin's wins.
Then reading order decides, then stable pane ID. UTERM-004's nearest rule takes the same tie rule, so the app keeps
one rule. Amended 2026-11-09; see Decision Log.

Rationale: reading order alone ignores the origin. Normalization makes a row of right splits flat, so in [A|B|C] with
origin C every pane is two edges away, and reading order picks A over the adjacent B. Tree position picks B. It uses
topology only, so the pick never changes when a divider moves, and it needs no window size. A geometric tie-break by
shared edge length would flip the pick when a divider moves, which "How nearest is measured" rejects. The most
recently focused pane would add hidden focus history, and UTERM-004 rejected focus-based picks because they change with
unrelated activity.

### Rank versus distance

A nearer pane may open the target at a lower rank than a farther one. A text viewer is the owner of Markdown. A
browser could be an alternate. Candidates: distance always wins; rank wins within a window; or rank filters first and
distance picks among the top rank.

Decision: rank filters first, and distance picks among the top rank. UTERM-015's `FileRouter` resolves the winning
applet unchanged, by the saved per-type choice, then specificity, then owner over alternate, across every applet. Only
panes of the winning applet are candidates, and distance picks among them. URL schemes resolve by rank alone. They
have no saved choice and no chooser, and two applets claiming one scheme at the same rank fail a test, as two applets
claiming one type do. Amended 2026-11-09; see Decision Log. When the
router finds several winners and would ask the user to pick, it asks first, then walks to the nearest pane of the
applet the user picked. When no pane of the winning applet is in the window, the open goes to "No capable pane".

Rationale: one resolver keeps UTERM-015's meaning of saved choice, specificity, and rank. Distance always winning
breaks UTERM-015's settled rule that a saved choice overrides rank. A `.json` saved for the data viewer would land in
a nearer text viewer. A folder from Finder would land in a nearby image viewer, where today it makes a terminal
pane. Ranking tiers by the applets present in the window would need a second resolver, and it
silently skips a saved choice whenever that applet has no pane in the window.

### Plain clicks and modifier clicks in the browser

A plain click on a link navigates the tab today. A Ctrl-click or Cmd-click asks for a new tab, which the walk serves
from the browser itself. Open: whether a modifier should skip the origin and send the link elsewhere, such as the
default browser.

Decision: no modifier skips the origin. A plain click navigates the tab. A Cmd-click opens a new tab in the same pane.
The browser opens that tab itself, since the walk would pick the origin. Nothing in a browser pane sends a link to the
default browser. Ctrl-click opens the context menu on macOS, so it is not a new-tab gesture. The question's premise
was corrected. Amended 2026-11-28; see Decision Log.

Rationale: one walk for every open, with no second mode. Cmd-Shift-click already means a new foreground tab in
Safari, so taking it over breaks a convention users rely on. A context-menu item "Open Link in Default Browser" would
be a scope addition the Motivation does not ask for, since its push is to keep links in uniterm. A modifier that skips
to the next browser pane has no caller. Leaves undone: no one-step way to send a link to the default browser. Copying
the link still works.

### How a link-opened tab restores

ADR-03 allows a restored browser tab to reload, and UTERM-005 restores only the selected tab. A tab a document opened
carries a URL the document's author chose, and every relaunch would fetch it again. Candidates: restore it like any
tab; restore it unloaded until selected, as UTERM-005 does for unselected tabs; or mark it so restore shows the URL and
waits.

Decision: restore it like any tab, by UTERM-005's rule unchanged. The browser's description gains no field.

Rationale: a Cmd-click on the same link in a web page also opens a selected tab with a URL the page's author chose. A
marker on walk-opened tabs would guard one of two identical paths. UTERM-005 already accepted the general risk, that a
side-effecting GET runs again when its tab is restored selected, and lazy loading limits it to one tab per pane. A
marker would also bump the browser's payload version under ADR-06, so a downgrade would keep every browser pane as raw
bytes. Restoring every tab unloaded would reverse UTERM-005's settled restore with no new evidence.

### How a batch walks

UTERM-015 settles one pane per file for a batch from Finder, and a batch of many files into one new window. The walk
has no rule for a batch. If every file walked, 20 images would each replace the last in the nearest image viewer, and a
batch with no capable pane would ask 20 times. Open: how a batch of files from one event walks.

Decision: a batch works like a drop. The batch's files are grouped by the applet each one resolves to, in the event's
order. Each group walks once, and the nearest pane of that applet adds a tab for each of its files, in order, and
selects the last. A group with no capable pane in the window opens in one new pane of that applet in the origin
window, splitting the largest pane, and that pane holds the group's files as tabs. Once the origin window has no room,
such a pane goes to a new window, as UTERM-015 settles. A folder routed to the terminal still opens a new terminal pane
of its own, since a terminal pane is never a target. The router's own prompts are asked once for the batch: the
confirmation above 10 files, and one chooser for each ambiguous type. Amended 2026-11-09 and 2026-11-26; see Decision
Log.

Rationale: the user chose on 2026-11-26 that a batch works like a drop, once viewers hold tabs under UTERM-062. A drop
of the same files onto a viewer adds one tab for each. One file and two files behave the same way, and the settled
"Sources" makes Finder files walk with no exception for count. The earlier rule spread a batch over capable panes and
split new panes for the rest, because each file would otherwise replace the last in one viewer. Adding tabs replaces
nothing, so that reason is gone.

### Terminal links from remote output

UTERM-015 counts a terminal Cmd-click as the user's act only on a target shown on Cmd-hover, since OSC 8 text can
differ from its target. Open: whether a web URL from remote output, such as an SSH session, opens through the walk
without asking, or needs the same marker and confirmation as a remote path.

Decision: an `http` or `https` URL opens through the walk after Cmd-hover has shown its target, with no extra question,
even on output that carries UTERM-015's remote marker. Paths and every other scheme on remote-marked output stay
refused, as UTERM-015 settles. This amends UTERM-015's "a click on marked output opens nothing" for web URLs only.

Rationale: UTERM-015 refuses remote output for two reasons, and neither applies to a web URL. A path names a file on
another host, but a web URL names the same resource from any host, except a local address, which "Loopback and
private addresses from remote output" covers. A program chose the text, but Cmd-hover already
shows the real target. Local output can print any OSC 8 URL too, so remoteness says nothing about who wrote it. The
settled shared-session decision already accepts a clicked link's cookie exposure. Refusing web URLs would buy no
protection and would turn off every web link in a pane for the life of one `ssh` session, on a libghostty that cannot
mark rows. Asking on each click repeats what hover showed. Asking once per pane would be a grant with no owner, scope,
or end.

### The prompt when nothing opens a file

For a file from Finder, "let macOS handle it" can route straight back to uniterm, when uniterm is the file's default
app. Candidates: offer "Open in a new pane" in place of macOS for files; offer the other apps that open the type; or
offer only cancel.

Decision: no prompt for files. When the window holds no pane of the applet that `FileRouter` resolves, the file opens
in a new pane of that applet beside the origin pane, by UTERM-015's built placement. It opens in a new window when
there is no room, a sheet is up, or no window exists. A batch group with no capable pane keeps the rule in "How a
batch walks". The macOS-or-cancel prompt stays for URLs. A file type no applet declares is refused before any walk, as UTERM-015 settles.

Rationale: "let macOS handle it" loops when the user made uniterm the file's default app. Launch Services sends the
file back, from a sender that matches no Apple opener, so uniterm refuses it or asks to allow it, and then asks the
same question again. Without that loop, macOS opens another app, which overrides the user's choice of uniterm.

A prompt would also contradict the settled batch rule. A batch group with no capable pane already opens in a new pane
with no question, so one fewer capable pane would add a question. A window of only terminals, the most common window, would prompt on
every routed file, where UTERM-015 opens it today with no prompt. Leaves undone: a file open has no one-step hand-off
to another app. Finder's Open With still covers that.

### How Reopen restores a replaced document

Withdrawn on 2026-11-26. A routed open adds a tab under UTERM-062, so no user open replaces a document, and there is no
replaced document to restore. A tab a routed open added comes back through Reopen Closed Tab or Pane as any closed tab
does. The decision the review settled here, a replaced-document entry on the window's close ledger, is in the Decision
Log.

### Applets whose open makes a new pane

The terminal declares folders at the owner rank, but it opens a folder by making a new terminal pane, never in place.
Open: whether such an applet's existing panes count as capable, and where the new pane goes.

Decision: for a file target, a pane is capable in place only when its applet takes a file as its source, which the
applet contract already says through `SourceReplacing`. A URL target is capable in any pane whose applet declares its
scheme, since the browser opens a URL as a new tab, not as its source. No declaration field is added. The terminal's panes are therefore never candidates. A
folder whose winning applet is the terminal takes the file no-capable-pane path, a new terminal pane beside the
origin, as UTERM-015 builds today. A script folder open of that kind makes a new terminal pane beside the script's
source pane when the script holds pane control, and fails otherwise. Amended 2026-11-22; see Decision Log.

Rationale: UTERM-015 settles that a routed folder "is never handed to a running terminal". Deriving the test from the
contract keeps one source of truth, so no flag can drift from the conformance. Counting terminal panes as capable
would hand a folder to a running terminal, which UTERM-015 rules out. Placing beside the capable terminal would move
the pane away from the user's origin with no reason.

### Loopback and private addresses from remote output

"Terminal links from remote output" opens web URLs from remote output. A loopback, link-local, or private address
printed on a remote host resolves on this Mac instead, with the user's cookies. That is right under an `ssh -L`
forward and wrong otherwise. Open: what a click on such a URL does on remote-marked output.

Decision: a hover notice. On remote-marked output, Cmd-hover on a URL whose host is `localhost`, or a loopback,
unspecified, link-local, or private-range literal, says the address resolves on this Mac. The click still opens it.
The host is classified as WebKit parses it, not from the raw text. A host the classifier cannot read gets the notice
too. Amended 2026-12-12; see Decision Log.

Leaves undone: a hostname that resolves to a local address, or a DNS rebinding, gets no notice. A remote client
UTERM-015 does not mark gets no notice either. WebKit does not expose the resolved address, and resolving on hover
would send a lookup the remote side can see.

Rationale: it names the one way a remote web URL differs, while keeping the `ssh -L` case working. Refusing would break
the forwarded case the question calls correct. Under UTERM-015's whole-pane marker it would also refuse local
`localhost` links after any `ssh` in the pane. Asking repeats what hover showed, the same as the rejected ask in
"Terminal links from remote output".

### Version skew of the file open call

The file open call crosses deploy units. On one side are the bundled Janet helper, native controllers, and external
programs, which send it. On the other is the app, which answers it.

Decision: old to new changes nothing. An older helper, controller, or program never sends the call, and every call it
does send keeps its tag and meaning. New to old is refused by name: an older app does not know the call's tag, so it
refuses the call before any effect, with text that names the tag and says to update. Neither side depends on a deploy
order. Added 2026-12-12; see Decision Log.

Rationale: the call takes a tag no call used or retired, at ScriptWire 0 under UTERM-063, so no existing message
changes meaning and each side meets only calls it reads or refuses by name.

## Design Decisions (Open)

None.

## Risks

- **A document's author can trigger authenticated requests** — likelihood: low, impact: medium. A clicked link in a
  document opens in the shared browser session, so a one-click confirm link runs as the user.
  Accepted: this is the same exposure as a regular browser. A link in a PDF opened in Preview, or on any web page,
  reaches the default browser with the user's cookies too. A relaunch fetches a link-opened tab again when it is
  restored selected, the same as any tab. UTERM-005 accepted that in its risk that restore repeats a side-effecting GET.
  Script and controller opens reach only browser panes the requester created, under browser navigation. A terminal
  click on a remote web URL opens only after Cmd-hover has shown its target.
- **A routed open lands in a nearby viewer the user did not expect** — likelihood: medium, impact: low. A file opened
  from Finder adds a tab to the nearest viewer of its type. Accepted: nothing the viewer showed is replaced, the new tab
  closes in one step, and the walk only adds to a pane of the applet the router resolves for that file.
- **A batch adds many tabs to one viewer** — likelihood: medium, impact: low. Twenty images from Finder become twenty
  tabs in the nearest image viewer. Accepted: a drop of the same files does the same, a batch above 10 files still asks
  first, and the shared tab bar scrolls under UTERM-041.
- **A remote URL resolves on this Mac** — likelihood: low, impact: medium. A remote program can print a link to a
  local service, and the click sends it with the user's cookies. Mitigation: Cmd-hover shows the target and says a
  loopback, link-local, or private address resolves on this Mac. Accepted for the rest: a hostname that resolves
  locally gets no notice, since WebKit does not expose the resolved address.
- **Prerequisites are unbuilt and may shift** — likelihood: medium, impact: medium. M4 rests on UTERM-015 M6's hover
  and remote marker. M5 rests on UTERM-004 M6, UTERM-005 M8, and UTERM-015 M4. Mitigation: each milestone names what it
  starts after. A change to those designs reaches this proposal when the milestone starts.
- **Other proposals' settled rules drift from this one** — likelihood: medium, impact: medium. This proposal amends
  UTERM-004's tie rule, and UTERM-015's batch placement and remote-marker rule, and the review edits none of those
  files. Mitigation: each milestone that changes another proposal's rule has a check that the other
  proposal records the change.
- **UTERM-015's placement tests and behavior change** — likelihood: high, impact: medium. Its routed-pane placement is
  built and tested. Mitigation: a milestone amends UTERM-015 and moves its placement tests to the walk, in one change.
- **The capability contract becomes a cross-applet contract** — likelihood: high, impact: medium. Every applet, and
  every later one, declares what it opens. Mitigation: the contract builds on UTERM-015's type declarations, which
  applets already make. It is static data, so a catalog test catches two applets claiming one scheme or type at the
  same rank.
- **Script and controller opens widen the control surface** — likelihood: medium, impact: high. Opening content in a
  pane is a new effect. Mitigation: it adds no power. URL opens use UTERM-005's browser navigation and file opens use
  UTERM-015's path-reading power, and the walk filters by the requester's authority before distance, so an open
  never lands in a pane the user made.

## Milestones

### M1: The walk and the capability contract

**Status:** DONE

- Each applet declares what it opens, and the walk checks the origin pane first, then the window's other panes in
  order of distance, without asking any pane
- The walk is tested with fixture applets and fixture pane trees, with no production viewer
- With no capable pane for a URL, the user is asked to let macOS handle the open or to cancel, and cancel does nothing
- A user open with no origin pane starts at the focused pane of the most recently key window
- The walk never chooses a pane in another window
- A pane that cannot open the target right now handles the open the way its own Open… does, and the walk never moves
  the open to a farther pane
- A `file:` URL is never matched by its scheme. A source that opens one sends it as a file, and one that reaches the
  link route is refused. Amended 2026-12-12; see Decision Log.
- An origin pane that closes while a user open is in flight is revalidated at placement, and the open falls back to
  the no-origin anchor
- The distance metric lives in the pane model, and UTERM-004's nearest rule can call the same code
- When UTERM-061 M1 has already built the shared metric and tie rule, this milestone reuses them and builds no second
  copy, and the find query's nearest ordering calls them. Amended 2026-11-28; see Decision Log.
- In a flat row [A|B|C] with origin C and capable panes A and B, the open goes to B, and moving a divider never
  changes the pick
- In the tree H[A, V[O, H[C, D]]] with origin O and capable panes A and C, the open goes to C
- The tie rule reads its shared splits on the same normalized tree, with group wrappers transparent, as the metric
- UTERM-004's proposal records that its nearest rule takes this tie rule and the shared metric code
- A user open never lands in a pane inside a group a controller owns
- A file resolves its winning applet through `FileRouter` unchanged, and a saved per-type choice is honored even when
  a pane of another applet is nearer

**As built:**

- The walk is `OpenWalk` in the window kit. `RoutedOpener.route(_:from:caller:lifetime:)` is its entry point for a
  link. It answers with a destination pane, a hand-off to macOS, a cancel, or a refusal. A `file:` URL is refused
  before any path is looked at. Delivery is the caller's. The window's link delivery calls it, from M2. The user's
  files walk through `openNearest`, from M3, and a program's file open has a route of its own, from M5. Amended
  2026-12-12; see Decision Log.
- The caller is the user or a program. A user whose origin is gone starts at the focused pane of the window that was
  key last. A program whose pane is gone is refused by name before any path is looked at, and never takes the user's
  focus, as ADR-16 P3 requires. A program's open also never hands a link to macOS.
- A program's open never walks. `OpenWalk.programDestination` takes only the pane the program names, and only when its
  applet is the winning type. A file also needs an applet that takes a file as its source. Otherwise a URL open is
  refused by name. A program's file open makes a new pane only by placement, never by a walk; see M5. A program's open
  never reaches a pane the user made by position, as ADR-14 requires. `userCandidates` serves the user's walk alone.
  Amended 2026-12-12; see Decision Log.
- `MainWindowController.userCandidates(appletTypeID:in:)` holds the controller-owned-group filter, so the walk and
  UTERM-061's palette share it.
- The pane model's `nearestOrder(from:)` and `nearest(from:among:)` hold the metric and the tie rule once. They return
  nil for an origin outside the tree, and each caller names its fallback. The walk falls back to reading order, and the
  scripts' `{:nearest kind}` takes its first candidate. UTERM-061 M1 had not built them first, so it reuses these.
- The scripts' nearest pick calls them. The test that pinned reading-order ties still passes, since the tie rule and
  reading order agree on its tree. `NearestOrderTests` pins the trees where they part.
- The router's hand-off seam is its own `SystemHandoff`, since the window kit cannot reach the browser's `URLOpening`,
  which M2 removes.
- The browser declares `http` and `https` at the owner rank. It is static data, and M2 wires delivery with the new-tab
  entry point. A catalog test checks that the shipped schemes pass the audit and resolve to the browser.
- UTERM-004 records the tie rule as superseded in part; see its Decision Log.

### M2: Links from the text viewer and the browser

**Status:** DONE

- A web link clicked in a PDF, an RTF or Word document, or Markdown opens as a new tab in the nearest browser pane in
  the window
- With no browser pane in the window, the user is asked, and macOS opens the link in the default browser
- A Cmd-click on a link in a browser pane opens a new tab in that same pane, whether WebKit delivers it as a new
  window or as a navigation carrying the command modifier
- A Cmd-click counts only with a real mouse-up, under the browser's existing gesture gate
- The browser's non-web scheme hand-offs go through the walk, and still ask before opening another app
- A link opened this way uses the browser's shared website data store
- A `mailto:` link opens the mail app without asking, through the walk
- No applet holds a `URLOpening`, and every hand-off to another app goes through the router
- A document link with a scheme other than `http`, `https`, or `mailto`, and a browser link to `file:`, are still
  refused before the walk
- UTERM-007's and UTERM-005's proposals record that their link hand-offs now go through the walk

**As built:**

- The host call is `applet(_:openLink:)` on `AppletHost`. It takes a request with the address, the caller, and a lifetime. It
  is async and answers `opened`, `cancelled`, or `refused`.
  It is named apart from the file call, since two overloads of one name made a file click in an async task pick the
  link call. A host with no router refuses with a message. `PaneStatusHost` binds it to its pane, so an applet cannot
  claim another origin.
- The window routes the link as the request's caller, the user's for a click, from the clicked pane. A pane route goes to the pane's applet through the
  new `URLTabOpening` contract in the applet kit, and the pane takes focus. A hand-off to macOS and a cancel answer as
  such. The router refuses a `file:` URL that reaches the link route, with a message. Amended 2026-12-12; see
  Decision Log.
- `BrowserApplet.openLink(_:)` opens a tab after the selected one, selects it, loads it, and takes the keyboard only
  when the pane held it. The address meets the page scheme rule, and a refused scheme posts and opens nothing. The tab
  uses the pane's one website data store, restores like any tab, and never counts toward the page tab limit.
- A Cmd-click that WebKit delivers as a navigation is cancelled and opened with `openLink`. It needs the real mouse-up
  gate, a main-frame link, a target frame, the command modifier, and an `http` or `https` address. A Cmd-click delivered
  as a new window still goes through the existing window path. A scripted click carrying the modifier is not a user
  click, so it navigates as before. A link in a subframe, a navigation with no target frame, and a `file:` link open no
  tab from this gate.
- The browser's hand-off keeps its guards: the real mouse-up, the selected tab, and one hand-off at a time per tab. It
  then calls the host. The window asks, with its own question naming the app, except for `mailto:`. `URLOpening`,
  `WorkspaceURLOpener`, the browser's `opener` service, and the browser's own app question are gone. The text viewer's
  link handler delivers through the host. Its scheme filter still runs first.
- The window's hand-off question can end before the user answers. A caller passes a lifetime with its request. The
  browser ends it when the tab stops, closes, or loads another page, and when the pane closes. The text viewer ends it
  when the pane closes or shows another document. The question ends as a cancel, and the router checks the lifetime
  again before it opens the app, so a late yes opens nothing. Questions on one window ask one at a time. A queued one
  whose lifetime ended never shows.
- A request carries its caller. A controller's navigate, the remote `open` command, and a layout seed are a program's,
  so they are refused when no pane opens them and never reach another app. The seed is a program's, since only a
  program's layout request makes one. Restoring a saved layout builds the pane from its description and uses neither.
  A user's click or typed address is the user's.
- A Cmd-click in a background tab, a pane that closed, and a link no pane can take each post one warning. A pane or
  window that is gone has no status bar to post to, so a link to a pane whose window is gone is dropped.
- The window posts a refused hand-off to its own status, not to the pane's. The pane marks a typed address invalid.
  A refusal of a user's click reaches the bar as a turn from the window, so it never takes the lesser signal a restored
  tab's own notices use. The browser test that pinned the pane's own refusal now pins that the click goes to the window
  as the user's and that the pane posts nothing of its own.
- The router's question and the browser's old question differ in words. The router's names the app and shortens the
  address, and says no pane in the window opens it.
- UTERM-005 and UTERM-007 are implemented, so each records the change as superseded in part, with a Decision Log entry.

### M3: Files from Finder and File > Open

**Status:** DONE

Starts after UTERM-062 M5, so every viewer takes an open as a tab.

- A file from Finder, the Dock, or Cmd-O opens in the nearest pane that opens its type, which adds a tab and selects it
- A routed open into a map viewer with unsaved edits adds a tab, asks nothing, and leaves the edited tab as it was
- Reopen Closed Tab or Pane brings back a tab a routed open added, as it brings back any closed tab
- Routed opens that a program makes and that add a tab spend UTERM-075's opening kind, keyed on the terminal session
  for `uniterm open` and on the sending app for a Launch Services sender. The user's own opens spend nothing. Amended
  2026-12-05; see Decision Log.
- A folder routed to the terminal opens in a new terminal pane beside the origin, and no existing terminal pane is
  ever a candidate
- A catalog test checks that a file target is matched in place only in applets that take a file as a tab, and a URL
  target in any applet that declares its scheme
- A batch waits for the batch confirmation and any type chooser to close before it opens anything
- A batch group with no capable pane opens in one new pane that holds its files as tabs, and in a new window once the
  origin window has no room
- A catalog test checks that every applet declaring a URL scheme opens a URL as a new tab
- Each applet's own Open… still opens in its own pane
- UTERM-015's routed-placement tests are amended to the walk, and its proposal records the change
- Three images from Finder with one image viewer in the window open as three tabs in that viewer, in Finder's order,
  with the third selected, the same as a drop of the three
- A batch of two images and two CSV files adds two tabs to the nearest image viewer and two to the nearest data viewer
- The batch confirmation above 10 files says how many files open as tabs and how many new panes open
- A batch asks the type chooser once for each ambiguous type
- A file whose applet has no pane in the window opens, with no prompt, in a new pane of that applet beside the origin,
  or in a new window when there is no room, a sheet is up, or no window exists
- That new pane never joins a group a controller owns
- A saved per-type choice whose applet has no pane opens a new pane of the saved applet, not of a nearer one

**As built:**

- The user's opens go through `RoutedOpener.openNearest`. Finder and the Dock reach it through the launch coordinator,
  and File > Open through its command. Open With walks to the nearest pane of the picked applet too, and Clear Saved
  Choice routes the file again through the same walk; see Decision Log. Each file resolves through `FileRouter`, and
  each group takes the walk's own destination. A pane adds its files through the existing `TabAdding` call, so no
  viewer changed. Amended 2026-12-12; see Decision Log.
- A program's open never walks. An allowed Launch Services sender and `uniterm open` keep one new pane for each file:
  one file beside the program's pane, and a batch in one new window. A terminal click keeps it too, until M4. So no
  program's open adds a tab yet, and the opening kind it spends at admission, which UTERM-075 built, is the whole of
  the spend check. The user's own opens still spend nothing. A test pins each of these; see Decision Log. Amended
  2026-12-12: M5 settled that this placement stays for `uniterm open` and a sender; see Decision Log.
- The questions come in this order: the type chooser, once for each ambiguous type, then the confirmation above 10
  files, which counts the tabs and the new panes. The router types the files before the confirmation, so it can count
  them; see Decision Log. A group pane waits for the confirmation's sheet to leave its window before it is placed.
- The confirmation counts a group's new pane from the catalog's list of applet types that take a file as a tab,
  since no applet is made before the user answers. A catalog test holds the list, and the walk's own test for a file,
  to the applets' conformances; see Decision Log.
- A pane that the walk finds but that holds no tabs gets no file. Its group opens in a new pane instead. No shipped
  applet is such a pane, as the catalog test proves.
- A routed tab in a map with unsaved edits asks nothing and leaves the edited tab. A map test drives it through the
  same tab-adding call the walk makes. Unchanged from UTERM-062, and proven there: Reopen Closed Tab or Pane brings
  back any closed tab, and each applet's own Open… opens in its pane.
- `uniterm open`'s help said every path opens "in a new pane beside" the command's pane. It now says a batch opens in a
  new window and no path opens in a pane already open.
- UTERM-015 records the change as superseded in part, with a Decision Log entry. Its placement tests that cover the
  user's sources moved to the walk: beside the origin in the file's folder, the largest pane for a batch, and a new
  window for a sheet, a full window, or no window. The tests of the old placement stay, since `uniterm open` and an
  allowed Launch Services sender use every case of it. Amended 2026-12-12: M4 moved terminal clicks to the walk; see
  Decision Log.
- The confirmation counts only the files that would open, and a decline still posts the refusals; see Decision Log.
- Left to the user: an open from the real Finder and the real Dock, one file and a batch, landing as tabs in the
  nearest viewer. No test can send an event as Finder, so a sender fixture covers it.

### M4: Terminal clicks

**Status:** DONE

Starts after UTERM-015 M6, which builds Cmd-hover, the binding to the shown target, and the remote marker, and after
UTERM-062 M5, so a clicked file adds a tab.

Amended 2026-12-12; see Decision Log.

- A Cmd-click on an `http` or `https` URL in a terminal pane, printed or as an OSC 8 link's target, opens through the
  walk. One with a user name before its host is refused
- A Cmd-click on a path opens through the walk, under UTERM-015's rules for who may open
- The open-URL action reaches the app through the terminal surface protocol, per ADR-01
- An OSC 8 `file:` link opens as a file, under the same rules as a clicked path
- An `http` or `https` URL on remote-marked output opens after Cmd-hover has shown it, and a path or any other scheme
  on remote-marked output opens nothing
- Cmd-hover on a remote-marked URL whose host is `localhost` or a loopback, link-local, or private-range literal says
  the address resolves on this Mac, and the click still opens it
- The notice classifies the host as WebKit parses it, so `0.0.0.0`, `[::1]`, IPv4-mapped IPv6, and short or numeric
  forms such as `127.1` and `2130706433` all get it, which a plain check of the URL's host string does not pass
- The terminal's own scheme filter for a Cmd-click on local output is stated and tested
- UTERM-015's proposal records the new hover notice in M6's display
- UTERM-015's proposal records that its remote-marker rule no longer refuses web URLs, and its M6 check that a web
  URL click does nothing is amended
- Cmd-hover on an `http` or `https` URL shows its real target, whatever its OSC 8 text says, in the form the window
  receives it

**As built:**

- The terminal sends a shown web address to the window as the user's link, through the M2 host call, with the tab's
  lifetime. So the walk, the hand-off question, and its end when the tab closes are M2's, unchanged. A web click has
  no per-tab bound; see Decision Log. A click on remote-marked output skips the remote refusal for web addresses only.
- The terminal's scheme filter is `http` and `https` as web links, and `file:` and absolute paths as files. Every
  other scheme does nothing and says nothing, on local and remote output alike. A web address with a user name, or
  with characters the overlay could not show, is refused with its own message, on remote output too. See Decision
  Log for both.
- Foundation encodes a non-ASCII host as punycode and a space as `%20`. The overlay shows that encoded address, which
  is what the window receives, and the click stays bound to the text libghostty reported; see Decision Log. A test
  pins that every web target is ASCII, right-to-left and mixed-script hosts included.
- The overlay never cuts a web address inside its host. The scheme and the authority WebKit reads the host from stay
  whole, with the character after them, and only the rest loses its middle. When even that does not fit, the label
  wraps to more lines. A path keeps the middle cut UTERM-015 settled. See Decision Log.
- The notice is a second line in the overlay, below the target, with its own accessibility identifier,
  `terminal-link-notice`. The target's label keeps holding only the target. It reads "This address resolves on this
  Mac, not on the other host." It shows only on remote-marked tabs.
- The host classifier lives in the browser's model module, which has no AppKit or WebKit, and the terminal now
  depends on it. It reads the authority and host by the WHATWG rules for special schemes, maps the host with NFKC,
  case folding, and default-ignorable removal, and parses IPv4 in every short, octal, hex, and whole-number form. A
  bracketed host goes to libc's IPv6 parser. It judges both the reported text and Foundation's form. A host it cannot
  read counts as local; see Decision Log for that and for the ranges.
- Residual. The mapping is not the whole UTS 46 table. A host that UTS 46 maps to a local literal and NFKC does not
  could miss the notice. A non-ASCII digit left in the last label counts as local, which covers the likely cases.
- A clicked path walks through `openNearest` from the clicked pane. A file adds a tab to the nearest viewer, and a
  folder for the terminal opens a new terminal pane beside the clicked one. No terminal click goes through the no-walk
  route now, so only a program's open does.
- The surface needed no change. libghostty already reports an OSC 8 link's target on hover and on click, and the
  integration test gained a row whose link text is itself a different web address.
- Two doc lines for the path click sat above the load-failure banner's handler. They moved with the handler.
- UTERM-015 records the change as superseded in part, with a Decision Log entry.
- Left to the user: how the notice reads in the overlay on a real remote session, such as `ssh` with `-L 8080:...`
  and a printed `http://localhost:8080/`, in both themes. `TerminalLinkUITests` attaches a screenshot of it from a
  scripted OSC 7. The notice also shows for a host the classifier cannot read, which WebKit will likely refuse.
- Not run at the milestone: `TerminalLinkUITests`, with its two new web tests. The UI runner timed out enabling
  automation mode. The UI tests built. After the row, on 2026-12-12 at 11:39, the class ran and passed, 4 of 4. See
  the row's report, `spec/reports/20261212-uterm-018-m3-m5-open-in-nearest-capable-pane.md`.

### M5: Scripts and controllers

**Status:** DONE

Starts after UTERM-004 M6, UTERM-005 M8, and UTERM-015 M4, which build the permission framework, browser navigation,
and the path-reading power, and after UTERM-062 M5, so a script's file open adds a tab.

- A script or controller can ask to open a URL under browser navigation, or a file under the path-reading power
- A program's open names the existing pane it lands in, or opens a new pane by placement, and never walks to an
  existing pane when it arrives. Two opens naming one pane land in that pane
- The walk considers only panes the requester may address, and a URL open reaches only browser panes it created
- An open from a script starts at its source pane, never at the focused pane. A program that runs in no uniterm tab
  starts beside its most recently opened pane that is still open in its own window, or else at that window's largest
  pane, as UTERM-069 settles. Amended 2026-12-12; see Decision Log.
- With no capable pane the requester may address, and no pane it may make, the request fails with a structured
  not-found error, asks nothing, and hands nothing to macOS
- A request without the power is refused before any pane is touched
- A script open of a type with several winning applets fails with the structured error and asks nothing
- A script open whose source pane closes in flight fails, and never falls back to the focused pane
- A script open makes a pane only for a file whose winning applet never takes a file in place, only under pane
  control, and beside its source pane. Without pane control it fails with the not-found error
- A pane a script open makes joins the run's owned group, as a pane from `open-pane` does
- With no room beside the source pane, a script open that may make a pane fails with an error before any question,
  and opens no window
- A script open that would make a browser pane, without browser navigation, is refused before any question or pane,
  with an error naming the power. When M5 lands before the browser declares file types, the check uses a test applet
  that declares a type and never takes a file in place
- A URL a script opens lands as the user's open does, selected and taking focus, per UTERM-037
- A script's file open into an existing viewer adds a tab and spends UTERM-075's opening kind, keyed by the run's source,
  and an open past it is refused as `rate-limited`. Amended 2026-12-05; see Decision Log.
- The open request travels in a message under UTERM-004's admission. ScriptWire is at 0 under UTERM-063, so the message
  lands in place, and a request a build cannot read is refused by name before any effect. Amended 2026-11-27; see
  Decision Log.

**As built:**

- The call is `open-file`, a new ScriptWire call under a tag no call used or retired. Janet calls it as
  `(uniterm/open-file path &named pane)`. ScriptWire and the scripting API stay at 0, and a build that does not know the
  call refuses its tag by name. It answers an outcome record: `opened` with the identities of the pane and the tab, and
  `new-pane` when it made one. A failure is `not-found`, `refused` for a missing path-read or browser navigation
  power, which the text names, or `rate-limited`. A missing pane control is `not-found`, since no pane the program may
  address takes the file. `cancelled` is an answer, not a failure. At M5 no file type asked the question it is kept
  for. UTERM-049 M3 made a tab file past 15 tabs ask it. See Decision Log for the shape, which UTERM-049 M3 builds
  on.
- One call serves scripts and native controllers, since both reach the host's call boundary. The host passes the run's
  read scope and its powers, and the window side reads them again after every wait. The checks run in a fixed order
  before any effect: the path's form, a named pane, path-read and the opening budget, the scoped open, the route, then
  pane control, browser navigation, the program's own pane, the pane's control, and room. A refusal before the scoped
  open reads no path. The refusals after it come once the descriptor is open: the route's, pane control, browser
  navigation, a disconnected source pane, and no room. The route needs the kind the scoped open found, and which power
  the open needs is known only after the route. At M5, every refusal added no tab or pane and spent no turn, and tests
  asserted each. UTERM-049 M3 added a tab file's question, which spends the open's turn as it shows. A cancel, or a
  refusal after the question, keeps that turn spent.
- The route resolves the file through `FileRouter`, with the kind the scoped open found, and lands only through
  `OpenWalk.programDestination`. It never walks, never asks, never posts, and never hands off. It is the only route
  a program's file takes. A `file:` URL that reaches the window's link path is refused for every caller, so nothing
  there asks the type chooser. Amended 2026-12-12; see Decision Log.
- A new pane is made only for an applet the catalog does not list as taking files as tabs, under pane control. A program
  in a tab opens it beside its own pane, which it must be able to address, as `open-pane` requires. A program that runs
  in no uniterm tab opens it where its `open-pane` in its own window does, through the same code. It joins the run's
  group and starts disconnected. A pane that loads a page needs browser navigation too. The catalog lists the browser as the one such
  applet, and a catalog test holds that list to the applets that declare a web scheme. At M5, a fixture applet stood
  in for the browser's file types. UTERM-049 M2 added those types, and UTERM-049 M3's tests also open a tab file
  into the browser's own type.
- A URL open stays the browser's `open` command, which already needs browser navigation and reaches only a pane the
  program may address. New tests pin both, beside the browser's tests that pin the selected tab and the keyboard.
- The open routes the real path of the descriptor the scope check judged, so a link the script names opens as the file
  it leads to. The descriptor stays open until the tab or pane is added. Right before, the descriptor must still lie in
  the scope and still have that real path; see Decision Log. Residual: the viewer and the factory then read the file
  again by path, since the viewers' open paths stay as they are. A swap of the file after that check reaches what the
  viewer reads. Only a program that can write the file system can make the swap: a native controller or an external
  program, neither of which is sandboxed. It rests on the ground UTERM-015 accepted for its hard-link risk: the swap
  needs write access to a directory in the scope. A sandboxed Janet script cannot make the swap.
- `uniterm open` and an allowed Launch Services sender keep one new pane for each file; see Decision Log. Their code
  comments already said so after M4, so no code changed for them.
- Left to the user: none beyond the UI runs. Not run at the milestone: `ScriptRunUITests`, with its one new test, and
  `ScriptOpenUITests`. The UI tests built. After the row, on 2026-12-12 at 11:39, `ScriptOpenUITests` passed, 2 of 2,
  and the new `ScriptRunUITests` test failed on its first run. The test waited on a pane number that no pane gets, and
  no product code was at fault. After the commit "Count the panes a script's opens leave, not a pane by number", the
  11:48 run of `ScriptRunUITests` passed, 6 of 6. See the row's report.

## Decision Log

- 2026-11-08: Drafted after the UTERM-007 hand check, where a PDF's web link opened the system browser. The user asked
  for cross-applet link routing as its own proposal.
- 2026-11-08: Settled with the user while drafting: one walk from the origin pane to the nearest capable pane; all four
  sources; files from Finder and Cmd-O follow it, and pane-local Open… stays; with no origin, start at the frontmost
  window's focused pane; stay in the window; ask macOS-or-cancel when nothing opens; take a fixed pick for ties; use
  the shared browser session for document links; keep a replaced document reopenable.
- 2026-11-08: Review start: 5 milestones, 7 settled decisions, 5 risks, no `**Live after:**` lines or row gates; out
  of scope: pane-local Open… stays in its own pane, and the walk never leaves the window. The user asked for an
  autonomous review of the 10 open questions, from the commit "Rate UTERM-018's link session risk the same as a
  regular browser".
- 2026-11-09: The capability contract is static only: applet type declarations gain URL schemes, and a pane that
  cannot open now handles the open as its own Open… does, never rerouting. (autonomous)
- 2026-11-09: "Nearest" is UTERM-004's shortest edge distance in the normalized pane tree, built once in the pane
  model. A geometric tie-break raised against it moves to "The tie rule". (autonomous)
- 2026-11-09: One window-level router, grown from `RoutedOpener`, owns the walk and the hand-off to macOS. Applets
  reach it through a host call and stop holding a `URLOpening`. (autonomous)
- 2026-11-09: Script and controller opens fold into UTERM-005's browser navigation and UTERM-015's path-reading power,
  and walk only panes the requester may address. A REPL script cannot open into the user's own browser pane.
  (autonomous)
- 2026-11-09: Amended three settled decisions to fit the decisions above. "One walk for every open" said the walk asks
  "the panes ever further from the origin, until it reaches the window's root", and now orders panes by edge distance.
  "An open with no origin pane" said a script with no pane starts at "the focused pane of the frontmost window", and a
  script now starts at its source pane; the user-open anchor now reads "most recently key window", matching UTERM-015.
  "No capable pane" asked the user for every open, and a script open now fails with an error instead. Focus never
  establishes authority under UTERM-004, and UTERM-004's nearest rule never falls back. (autonomous)
- 2026-11-09: Ties break by tree position: the candidate whose child index at the shared split is closest to the
  origin's wins, then reading order, then stable pane ID. UTERM-004's accepted tie rule, reading order then stable pane
  ID, takes the same rule. (autonomous, addition)
- 2026-11-09: Rank filters first: `FileRouter` resolves the winning applet unchanged, and distance picks among its
  panes. (autonomous)
- 2026-11-09: No browser modifier skips the origin. The Motivation and M2 named Ctrl-click as a new-tab gesture, which
  on macOS opens the context menu, so both now say Cmd-click. (autonomous)
- 2026-11-09: Added the open question "How a batch walks", which the review found: UTERM-015's batch rule has no
  counterpart in the walk.
- 2026-11-09: A link-opened tab restores like any tab, by UTERM-005's rule. The first risk is now accepted on that
  basis. (autonomous)
- 2026-11-09: A batch walks file by file, each taking an unused capable pane, with leftovers split into the origin
  window. (autonomous, addition)
- 2026-11-09: A web URL on remote terminal output opens after Cmd-hover shows it. Paths and other schemes stay
  refused. This amends UTERM-015's remote-marker rule for web URLs only. (autonomous, addition)
- 2026-11-09: A file with no capable pane opens in a new pane beside the origin, with no prompt. This amends the
  settled "No capable pane", which asked macOS-or-cancel for every open, and the Summary and M1 check that said so.
  macOS loops back to uniterm when it is the file's default app, and a prompt would contradict the batch rule.
  (autonomous)
- 2026-11-09: "How a batch walks" no longer counts the no-capable-pane prompt among a batch's prompts, since files
  have none. (autonomous)
- 2026-11-09: Coherence fixes. "The tie rule" compared child indices only, which is undefined when tied candidates
  share different splits; a deeper shared split now wins first. "Rank versus distance" said schemes "resolve the same
  way" as files, and now resolve by rank alone, since nothing writes a saved scheme choice. "How a batch walks" placed
  a file with no capable pane beside the origin and leftovers in the largest pane; both now split the largest pane,
  and a batch spans at most two windows. "One walk for every open" now says each source's own filter runs first.
  "No capable pane" now carves out `mailto:`. (autonomous)
- 2026-11-09: Tagged as additions the changes to other proposals' settled rules: UTERM-004's tie rule, UTERM-015's
  batch placement and remote-marker rule, and Reopen for a replaced document in UTERM-013. (autonomous, addition)
- 2026-11-09: Added three open questions the coherence review found: how Reopen restores a replaced document, what
  "capable" means for an applet whose open makes a new pane, and what a remote loopback or private-address URL does.
- 2026-11-09: A replace reports its commit to the host, and the window ledger keeps the old document for Reopen, which
  restores it in a new pane. It covers every replace, including a pane's own Open… and drops, beyond the walk opens the
  settled text named. The menu title stays. (autonomous, addition)
- 2026-11-09: Only applets that replace their source are capable in place, so a terminal pane is never a target.
  "What a pane does with an open" said a terminal pane "opens it the way UTERM-015 already defines", and now says the
  terminal opens a folder in a new pane. (autonomous)
- 2026-11-09: A remote-marked loopback or private-address URL gets a hover notice and still opens. M4's check said
  only "loopback or link-local", and now matches the decision. It adds a hover notice to UTERM-015 M6's display and a
  host classifier. (autonomous, addition)
- 2026-11-09: Re-check fixes. "Applets whose open makes a new pane" gated every target on replacing a source, which
  would exclude the browser from URL opens; the gate now applies to file targets only. "How a batch walks" claimed "a
  batch spans at most two windows", which fails once a second window fills; overflow now chains to further windows,
  as UTERM-015 settles. (autonomous)
- 2026-11-09: The proposal loop converged after three passes: the full pass, then two re-checks.
- 2026-11-09: Risk review. Added four risks: batch fragmentation, accepted; remote URLs that resolve locally, mitigated
  by the hover notice with the DNS gap accepted; unbuilt prerequisites, mitigated by starts-after lines; drift in other
  proposals, mitigated by record checks. Updated the replace and control-surface mitigations to the settled design. No
  risk is high likelihood and high impact. No decision is a one-way door: declarations are in-process, the browser
  description gains no field, and a redeploy reverts every change. (autonomous)
- 2026-11-09: Review gate: kept all. The user kept every amendment to their settled decisions and every addition,
  after asking when a terminal is a target today and what Reopen covering every replace means.
- 2026-11-09: ADR candidate (departs from the past): an applet never decides where content it opens goes; the window
  chooses the pane or app. Declined: the user chose to keep it in this proposal.
- 2026-11-09: Accepted by the user.
- 2026-11-09: "Several capable panes" said "A better tie rule waits until the simple one proves wrong", which "The
  tie rule" overtook. It now points there. The settling entries for the tie rule, batches, and remote web URLs now
  carry their `addition` tags directly. (autonomous)
- 2026-11-21: Amended M5's check on a URL a script opens. It said a URL opened by a script into a key-focused pane
  opens its tab unselected, per UTERM-005. ADR-12 was retracted on 2026-11-20, and UTERM-037 applied that to the
  browser's remote commands. A script's URL open now lands as the user's open does, selected and taking focus. That
  matches "What a pane does with an open", which says a browser opens the tab selected. (work-queue best guess)
- 2026-11-21: The user weighed "Scripts and controllers" after ADR-12's retraction and kept it. A script's open that
  finds no capable pane fails with a structured not-found error. It never creates a pane and never hands off to macOS,
  though the user's own open would. The user ruled that this is authority under ADR-14, since creating a pane or
  launching another app is a separate power. No decision text changes.
- 2026-11-21: "Scripts and controllers" now cites ADR-15 for its no-pane rule. The rule keeps its meaning. ADR-15
  names authority as the one thing kept apart from the user's behavior, and this rule rests on it.
- 2026-11-22 (addition): During the UTERM-049 review, the user chose that a script's file open may make a pane. It does so
  only for a file whose winning applet never takes a file in place, only under pane control, and beside the script's
  source pane. Pane creation stays its own power, as the 2026-11-21 ruling requires. "Scripts and controllers" said
  "a script's open does neither" and "a script holds neither through an open". "Applets whose open makes a new pane"
  said "A script folder open of that kind fails, since a script open never creates a pane", and its rationale said
  "which UTERM-004 forbids". M5's check said "A script open never creates a pane". UTERM-049 needs this so a script
  can open a tab file, which always opens in a new pane.
- 2026-11-22 (autonomous): The 2026-11-22 amendment missed three passages that still said a script open with no capable
  pane "fails with an error and asks nothing" and "never asks the user". They now allow the pane the amendment makes,
  and the question the user's own open of that file would show. A pane a script open makes joins the run's owned group.
  With no room, the open fails and opens no window, since a window is its own power. A cancelled question replies with
  a distinct result. M5's check on tab files moved to UTERM-049 M3, which owns that contract. The passages said "A
  script or controller open with no capable pane fails with an error and asks nothing" and "It never asks the user and
  never hands off to macOS".
- 2026-11-22 (autonomous): A script open that would make a browser pane needs browser navigation, whatever the file
  holds. That gate now lives here in M5, not only in UTERM-049 M3, so no build between the two milestones lets a script
  denied network access load a URL it wrote into a tab file. M5's check on a cancelled question moved to UTERM-049 M3,
  since only a tab file shows one.
- 2026-11-22: Scheduled as UTERM-018 M1-M5 in queue.md.
- 2026-11-26: Added an M1 check to reuse the shared metric and tie rule when UTERM-061 M1 built them first, and to
  check that the scripts' nearest-pane rule calls them. UTERM-061's review found M1 said only that UTERM-004's rule
  "can call the same code". Whichever of the two lands first builds the function.
- 2026-11-26: Amended for UTERM-062, which gives the viewers tabs. A routed open now adds a tab, as the pane's own
  Open… does. The user chose that a batch works like a drop: each applet's files become tabs in its nearest pane, and a
  group with no capable pane opens in one new pane holding its files as tabs. This replaces the rule that spread a batch
  over unused capable panes and split new panes for the rest. "How Reopen restores a replaced document" is withdrawn:
  it settled a replaced-document entry on the window's close ledger, restored in a new pane beside the replacing pane,
  with the map's "Discard and Open" captured first. No user open replaces a document now. M3 lost its replace, Reopen,
  and second-replace checks, and gained UTERM-062's rate bound. M3, M4, and M5 start after UTERM-062 M5. The risks on
  replacing a document and on fragmenting the window became risks on an unexpected tab and on many tabs.
- 2026-11-26: Split its queue row. M1-M2 keeps its place, and M3-M5 moved after UTERM-062 M1-M6, since M3 to M5
  route opens that now add a tab.
- 2026-11-27: Amended for UTERM-064, which removes every target picked when a program's call arrives. A script or
  controller open no longer walks: it names the existing pane it wants, found with the find query, or opens a new pane
  by placement. The user's own opens keep the walk. M5 gained the check.
- 2026-11-27: Its M1-M2 row moved up to follow UTERM-054 M1-M4, so UTERM-064, which uses M1's nearest-pane metric,
  lands before the program-facing rows.
- 2026-11-27: Brought in line with UTERM-063 at the user's direction. A checkable line said "The open request travels
  in a versioned schema under UTERM-004's admission, so an unsupported version is refused before any effect". Nothing
  carries a version at 0, so it now says the message lands in place and an unreadable request is refused by name. The
  Summary's "UTERM-004's versioned meanings and admission" now reads "meanings and admission".
- 2026-11-28: Amended "Plain clicks and modifier clicks in the browser". It said a Cmd-click "opens a new tab in the same
  pane, which the walk serves from the origin". M2 opens the tab from the browser itself for a Cmd-click that WebKit
  delivers as a navigation, since the origin always wins and the walk would only return the pane that asked. The user's
  click in any other applet goes through the walk. A Cmd-click delivered as a new window keeps WebKit's own window
  path, which already opens a tab in the same pane. (work-queue best guess)
- 2026-11-28: M2 review. The router's hand-off question is tied to its origin. A late yes after a tab stop, or after
  the pane closed, opens nothing, and questions on one window ask in turn. A controller's or layout seed's address for
  another app is refused, since a program's open never hands off to macOS under "Scripts and controllers". (work-queue
  best guess)
- 2026-11-28: M1-M2 row review. M1's As built said a program's open runs the walk over panes outside controller-owned
  groups, so it could land in a pane the user made. That broke ADR-14 and the "Scripts and controllers" decision, which
  says a program's open never walks. The route now sends a program's open only to the pane it names, when that pane can
  take it, and refuses it by name otherwise. A program's file open with no capable named pane still asks for a new pane
  beside it, as placement. The M1 As built bullets on the entry point and the caller were corrected, and the M2 bullet
  on the window's routing now says the caller is the request's. (autonomous)
- 2026-11-28: Amended M1's check "the scripts' nearest-pane rule calls them". UTERM-064 removed the `{:nearest kind}`
  target, so no script call picks a place when it arrives. The find query's nearest ordering calls the shared function
  in its place, from the caller's source pane, among the panes the caller may address. (autonomous)
- 2026-12-05: Amended for UTERM-075, whose decision "The opening budget replaces UTERM-062's rate bound on tab opens"
  the user made on 2026-11-29. M3's check said routed opens that add a tab follow UTERM-062's rate bound, keyed on the
  source pane for `uniterm open`. It now says a program's routed opens spend the opening kind, keyed on the terminal
  session, and the user's own opens spend nothing. M5's check said a script's file open into a viewer is refused as busy
  past UTERM-062's bound. It now spends the opening kind keyed by source and is refused as `rate-limited`. The Impacts
  entry for UTERM-062 follows. M3 and M5 are not started. (user decision, UTERM-075)
- 2026-12-12: M3 best guesses (work-queue best guess).
  1. Open With and Clear Saved Choice walk too. "Sources" names File > Open, and Open With sits beside it in the File
     menu. "Rank versus distance" walks to the nearest pane of the applet the user picks. If wrong, Open With splits a
     new pane beside the origin as before.
  2. A program's open never walks, and keeps one new pane for each file, until M5. That covers an allowed Launch
     Services sender and `uniterm open`. "Scripts and controllers" says a program's open never walks, and M5 owns where
     it lands. Grouping a program's batch into tabs would change its approval question, which says each path opens in
     its own pane. The M3 check on a program's routed opens that add a tab holds, since none adds a tab yet and every
     one spends at admission. If wrong, `uniterm open` and a sender's batch should group into tabs, and their questions
     change.
  3. "Takes a file as a tab" means the applet adopts `SourceReplacing`, as "Applets whose open makes a new pane" says.
     The catalog test also proves every such shipped applet adds a tab for each file.
  4. The type chooser asks before the confirmation, so the confirmation can count exactly. The router types every file
     before the confirmation. A user's own files may be typed before they ask, and a program's open asks before any
     path is looked at, as before. If wrong, the confirmation asks first and cannot count an ambiguous type.
  5. The confirmation reads, for example, "8 open as tabs in panes already in this window. 4 open in 2 new panes." It
     counts a group's new pane from a catalog list of the applet types that take a file as a tab, since no applet is
     made before the answer. The list is a new `BuiltInApplets` field, not a declaration field, and a catalog test holds
     it to the applets' conformances.
  6. A single file with no capable pane opens beside the origin, and a batch's group pane splits the largest pane, as
     "The prompt when nothing opens a file" and "How a batch walks" each say.
  7. `uniterm open`'s help was corrected to the placement it has, since it does not walk. The plan expected it to walk.
  8. A pane the walk finds but whose applet cannot add tabs gets no file, and its group opens a new pane instead. A
     routed file must never replace what a pane shows, under "What a pane does with an open". No shipped applet is
     such a pane, and the catalog test proves it. If wrong, such a pane would replace its source, which no decision
     allows.
- 2026-12-12: Amended "Sources" for M3's review. Its second item read "Files opened from Finder, the Dock, and File >
  Open (Cmd-O)." It now also names File > Open With, and the file Open With's Clear Saved Choice routes again, since
  M3 walks both; see best guess 1 above. (work-queue best guess)
- 2026-12-12: M3 review fix. The batch confirmation counted every file the user chose, refused ones included, while its
  detail counted only the files that open. A decline also dropped the refusals unposted. The confirmation now asks only
  when more than 10 files would open, its title counts those, and refusals are posted whether or not the user
  confirms. A program's open and a terminal click ask before any path is looked at, so their question still counts
  every file. (work-queue best guess)
- 2026-12-12: M4 best guesses (work-queue best guess).
  1. The host classifier lives in the browser's model module, which imports no AppKit or WebKit and already holds the
     address rules. The terminal gains one package dependency on it. If wrong, it moves to the applet kit.
  2. On local output, `http` and `https` open as web links, `file:` opens as a path, and every other scheme opens
     nothing, `mailto` included. M4 says "web URL", and a printed app scheme would start another app. If wrong,
     `mailto` joins, and the walk opens the mail app without asking.
  3. The hover shows the address libghostty reported, which for an OSC 8 link is its target. When Foundation encodes
     it, such as a non-ASCII host as punycode or a space as `%20`, the overlay shows the encoded form, since that is
     what the window receives and what opens. The click stays bound to the reported text. If wrong, such an address
     is refused, and printed non-ASCII links stop opening.
  4. A web address with a user name before its host is refused, with its own message. `trusted.example@evil.example`
     reads as one host and loads the other, and a middle-cut overlay could hide which follows. This matches the
     `file:` link rule. If wrong, such addresses open and show whole.
  5. "Private-range" includes 100.64/10 and the old site-local fec0::/10. NAT64 64:ff9b::/96 is left out. 0.0.0.0/8
     and `::` count as unspecified, which the M4 check names through `0.0.0.0`. An IPv4-compatible `::a.b.c.d` is
     judged by the IPv4 inside it.
  6. A web click has no per-tab bound. Nothing parks a thread, the window asks its questions one at a time, and a
     queued question whose tab closed never shows. If wrong, a per-tab flag like the path click's would bound it.
  7. The notice appears only on remote-marked tabs, as the decision states.
  8. The path click handler moved beside the link handler in the window.
  9. The classifier fails toward the notice. A host whose last label is a number but which fails the IPv4 parse, a
     bracketed host libc rejects or one with a zone, bytes that are not UTF-8, an empty host, and a non-ASCII digit in
     the last label all count as local. WebKit refuses most of them, so the notice costs nothing, and a reading where
     the two parsers part still warns. Both the reported text and Foundation's form are judged.
- 2026-12-12: Amended M4's first check and its last for the best guesses above. The first said "A Cmd-click on a web
  URL or OSC 8 link in a terminal pane opens through the walk". It now names `http` and `https`, printed or as an OSC 8
  link's target, and refuses one with a user name. The last said Cmd-hover "shows its real target, whatever its OSC 8
  text says", and now adds "in the form the window receives it". Amended "Loopback and private addresses from remote
  output", which listed loopback, link-local, and private-range literals. It now adds unspecified literals and a host
  the classifier cannot read, per best guesses 5 and 9. (work-queue best guess)
- 2026-12-12: M4 review fix. The overlay cut every target in the middle, web addresses included. In a narrow pane,
  `https://accounts.example.com.attacker.example/…/accounts.example.com/login` read as
  `https://accounts.example.com…accounts.example.com/login`, the same hazard best guess 4 refuses user names for. A web
  address now keeps its scheme and authority whole, as WebKit's rules read them, plus the character after them. Only
  the rest is cut. When the scheme and host alone do not fit, the label wraps to more lines rather than refusing the
  address, since a wrap shows the host whole and keeps the link usable. An address whose authority WebKit would read
  only after stripping spaces is never cut at all. A path keeps the middle cut UTERM-015 M6 settled. It names a local
  file and has no host for a cut to forge. The review also asked whether a web target can hold non-ASCII. It cannot:
  Foundation punycodes every host it accepts, percent-encodes the rest, and refuses a host that breaks the bidi rule.
  A test pins it. (work-queue best guess)

- 2026-12-12: M5 best guesses (work-queue best guess).
  1. `uniterm open` and an allowed Launch Services sender keep their placement: one new pane for each file, never a
     walk, and never a tab in a pane that exists. M3's best guess 2 said this held "until M5", and it is now the
     outcome. Neither path can name a pane, and their own approval questions decide their authority under UTERM-015.
     M5's checks are about the `open-file` call. If wrong, a program's batch groups each applet's files as tabs in one
     new pane, and `uniterm open`'s and a sender's approval texts, which say each path opens in its own pane, change.
  2. The call's power in the call table is a new path-read entry. The lint then flags an `open-file` in a file that
     does not declare path-read. The call boundary asks nothing of it, since the scope is checked against the path at
     the read. If wrong, the table names no power, and the lint loses that finding.
  3. A named pane needs path-read and a pane the program may address, not pane control. It rests on "Scripts and
     controllers": "The path-reading power governs the read, not the target." ADR-14 P8 makes pane control a power of
     its own, and `open-tab` needs it to add a tab, so a review flagged a plausible conflict with P8. If the user rules
     that adding a tab is pane control, pane control joins for a named pane.
  4. Several winners, a named pane that does not take the file, and a type no applet opens all answer not-found, and a
     named pane never falls through to a new pane. "The structured error" in the several-winners check reads as the
     not-found the check before it names. If wrong, several winners answer `refused`.
  5. A program that runs in no uniterm tab follows the rule UTERM-069 settled on 2026-11-26 for an open into its own
     window. Its new pane goes beside its most recently opened pane that is still open there, or else splits the
     window's largest pane. The call shares `open-pane`'s code for that pick. With no window, it gets the existing
     open-a-pane-first error. It never uses the user's focus. A program in a tab opens beside its own pane, which it
     must be able to address, as `open-pane` requires of the pane it names. If wrong, a disconnected source pane would
     not stop a made pane, which ADR-14 P12 rules out.
  6. A pane the call makes starts disconnected, as `open-pane` defaults. If wrong, the call gains a control option.
  7. A tab the call adds is owned by the program, so its identity is in the program's tab scope. UTERM-049 says tabs
     from a tab file are not controller tabs, which its M3 decides for the tabs inside such a pane.
  8. The applets whose pane loads a page are a catalog list, which holds the browser now. If wrong, the rule reads
     each declaration's schemes, and a fixture applet would declare one.
  9. A cancelled question answers an outcome record, `{:outcome cancelled}`, not a new failure kind, so an older
     program's reader of failure kinds never meets an unknown one. No file type asks a question in M5, so nothing
     produces it yet. A test pins the record.
  10. Pane control or browser navigation that the run declared and that does not stand is refused, never asked. The
      call boundary returns before the extra-power question for a call whose table power it does not check, and which
      power a file open needs is known only after the route. The refusal says the run declared the power.
  11. The open routes and delivers the real path of the descriptor the scoped open judged, not the spelling the script
      sent, and holds the descriptor until the add. A link in scope that leads to a file in scope opens as that file.
  12. The opening budget is checked before the path is opened and spent at the effect, so a program past its budget
      opens no descriptor.
  13. A program with no path-read power, and one that declared it and holds it only once, are refused with text that
      names path-read. Either knows its own grant, so the text says nothing about any path. A path outside the scope
      gets the one uniform answer.
- 2026-12-12: Amended M5's fourth check, "An open with no origin pane", and the second paragraph of "Scripts and
  controllers", as a correction of fact. Each said a caller with no tab of its own starts at "the source pane the user
  granted an unbound caller" or "the source pane the user granted it". UTERM-069 removed Grant Access, and settled on
  2026-11-26 where such a program's open into its own window lands: beside its most recently opened pane that is still
  open there, or else at the window's largest pane. Each text now states that rule in place of the stale wording.
  (work-queue best guess)
- 2026-12-12: Added the settled decision "Version skew of the file open call", from M5's review. Old to new changes
  nothing, new to old is refused by name, and nothing depends on a deploy order. (work-queue best guess)
- 2026-12-12: M5 review fix. The check right before delivery asked only that the descriptor still lay in the scope, not
  that its real path was still the path delivered. A file renamed inside the scope, with a link to a file outside put
  in its old place, passed the check while the viewer was handed the link. A regression test saw the tab added. The
  check now also requires the descriptor's real path to equal the delivered path. (work-queue best guess)
- 2026-12-12: M5 fix. A program's route of a file through the window's link path asked the type chooser when several
  applets won the file, so a program's open could raise a question the user's own open asks. A regression test saw it
  route to the chooser's pick. The route now refuses such a file for a program and asks nothing. Production builds the
  router with no chooser, so the app behaved the same before. (work-queue best guess)
- 2026-12-12: M3-M5 row review. The link route's file branch ran only in tests. Its one production caller is the
  window's link delivery. The terminal sends it only `http` and `https`, the text viewer only `http`, `https`, and
  `mailto`, and the browser's hand-off never `file`. The user's files walk through `openNearest`, and a program's
  `open-file` takes its own route. So the file branch, its new-pane answer, and the window's arm for that answer are
  removed, with the M5 fix above that lived in the branch. A `file:` URL that still reaches the link route is refused
  before any path is looked at, for every caller, and nothing is asked or handed off. It was already refused in every
  production case, with one of three texts after the path was typed. The walk's tests that covered only the branch
  moved to `openNearest` where it lacked them: an origin that closes while the chooser is up, a new pane placed after
  that wait, and a saved choice whose applet has a farther pane. Texts amended:
  M1's check "A `file:` URL is matched as a file, not by its scheme" now says one is never matched by its scheme, a
  source sends it as a file, and the link route refuses it. M1's first As built bullet named `route` as the walk's
  entry point with "a new pane for a file" among its answers. It now names `route` as the entry point for a link, and
  `openNearest` and the program's own route for files. M1's third As built bullet said a program's file open "asks
  for a new pane beside the program's pane". It now points to M5's placement. M2's As built said "A `newPane` route
  cannot come from a link, so it is refused with a message". It now says the router refuses a `file:` URL. M3's first
  As built bullet said files resolve "as `route` does", which no longer holds. M5's As built said a program's route
  through the link path "stops asking the type chooser". It now says that path refuses every `file:` URL.
  "The capability contract" still reads that a `file:` URL becomes a file target before it is matched. Each source
  that opens one converts it first, and the router never matches one by scheme, so it is left as written.
  (work-queue best guess)
- 2026-12-12: M3-M5 row review, correction of fact. M3's As built said the tests of the old placement stay "since
  programs and terminal clicks use every case of it". M4 moved terminal clicks to the walk, so it now names
  `uniterm open` and an allowed Launch Services sender. (work-queue best guess)
- 2026-12-12: Final review, correction of fact in the M4 and M5 As built blocks. Each now says what held at the
  milestone and what later work changed. (work-queue best guess)
  1. M5 said "A failure is `not-found`, `refused` for a missing power, which the text names, or `rate-limited`". A
     missing pane control was `not-found` at M5, as M5's check says. Only path-read and browser navigation are
     `refused`.
  2. M5 said "`cancelled` is an answer, not a failure, and no file type asks the question it is kept for". That held at
     M5. UTERM-049 M3 made a tab file past 15 tabs ask it.
  3. M5 said "Every refusal adds no tab or pane and spends no turn, and tests assert each". That held at M5. Under
     UTERM-049 M3, a tab file's question spends the turn as it shows, and a cancel or a later refusal keeps it spent.
  4. M5 said "A fixture applet stands in for the browser's file types, which UTERM-049 M2 adds". UTERM-049 M2 added
     them, and UTERM-049 M3's tests also use the browser's own type. The fixture stays.
  5. M4 said "Not run yet: `TerminalLinkUITests`, with its two new web tests. The UI runner timed out enabling
     automation mode, so the class has not run against this change. The UI tests build." M5 said "Not run:
     `ScriptRunUITests`, with its one new test, and `ScriptOpenUITests`. The UI tests build." The classes ran after
     the row on 2026-12-12. At 11:39 all six classes and `BrowserUITests` ran, 45 tests, with one failure. The
     `ScriptRunUITests` failure was a defect in the test, which waited on a pane number no pane gets. After the commit
     "Count the panes a script's opens leave, not a pane by number", the 11:48 rerun passed. The row's report holds the
     record.

## References

- ADR-01: libghostty is reached only through the terminal surface protocol
- ADR-02: panes are addressed by stable ID
- ADR-03: restored state never runs a program the user did not ask for
- ADR-04: applets declare their own keys and never take window keys
- ADR-09: control authority needs an authenticated requester and an explicit, scoped grant
- ADR-14: a controller controls what it opened, and each power is its own
- ADR-15: a program's operation is the user's; authority is its carve-out
