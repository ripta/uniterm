# UTERM-051: The Launch Reads the Layout Off the Main Thread

**Status:** implemented
**Created:** 2026-11-22
**Updated:** 2026-12-08

## Dependencies

- UTERM-001, for the window and layout restore
- UTERM-004, for the routed opens that wait on the launch

## Impacts

- UTERM-050 — "Where the typed decode runs" adds an off-main step to the terminal's restore, which UTERM-050 also
  changes. The step stays free of the directory check, which UTERM-050 moves into the session start.
- UTERM-052 — "Where the typed decode runs" lets the restore value carry each browser record's tree, so UTERM-052 M2
  can adopt it as the record's encoded form with no encode.

## ADR Deviations

- ADR-08 "The main thread may do local work whose duration uniterm bounds", no carve-out. A pane has no tab cap, so
  the launch restore and an undo reopen each build their applets on the main thread in time linear in the tab count.
  For the browser that is one tab object, one adopted record, and one cleaned title per tab. UTERM-053 owns it and
  records its own deviation, which the user accepted on 2026-11-22. The terminal makes one tab per stored tab in its
  restoring init. UTERM-053 left the terminal out of scope. The user accepted the terminal's part on 2026-11-22, in
  this proposal's review.
- ADR-08 "The main thread never waits on work whose duration uniterm does not bound" and "A design that must wait on
  the main thread names the bound that keeps the wait short", no carve-out. An undo reopen typed before its pane's
  preparation finishes blocks the main thread on that step, which runs on another thread. The wait is bounded only by
  one pane's decode, which grows with its tabs and their history. It also gives up the send-and-return rule that keeps
  cross-thread deadlock out by construction; see the risk "An early undo reopen deadlocks on its own step". The user
  accepted this wait on 2026-11-22; see "Undo reopen prepares its restore value when the pane closes".

## Summary

The launch stops reading and decoding the whole layout file on the main thread. That covers the file decode and each
applet's decode of its own payload. Undo reopen of a closed pane moves its decode off the main thread too. The design
questions below settle how.

## Motivation

Bug `20261122-layout-launch-read-runs-on-main-thread` records the problem. `applicationDidFinishLaunching` calls
`LayoutPersistence.launch` synchronously. That calls `LayoutStore.beginLaunch`, which reads the file with
`Data(contentsOf:)` and decodes it with `LayoutCodec.decode`.

A pane has no tab cap. A layout with one browser pane of 50,000 tabs took about 1,146 ms to read and decode in a debug
build. The file was 1.9 MB. The wait grows with the tab count.

The file decode is not the whole cost. `LayoutCodec` decodes each pane's payload only as far as a `JSONValue` tree.
Every applet's restoring init except the launcher's then calls `JSONValue.decoded(as:)` on its payload. That function
encodes the tree back to bytes and decodes them into the typed struct. It runs inside `windows.open(restoring:)` on the
main thread. The layout file never holds undo state, so at launch the undo decode has nothing to read.

A review measurement split the restore's cost for one browser pane. The Decision Log holds the numbers. Building the
payload's `JSONValue` tree is about six times the cost of the `decoded(as:)` round trip. The browser's tab bar costs
more than both together: it builds one view per tab on the main thread. Bug
`20261122-browser-tab-bar-builds-a-view-per-tab-on-main-thread` records that cost, which every refresh also pays.

No window exists during the wait. What freezes is the menu bar, the Dock, Cmd-Q, and the handling of open events. Moving
the work off the main thread does not shorten the time to the first window. It keeps the app responsive while the user
waits.

ADR-08 allows only local work whose duration uniterm bounds on the main thread. These decodes have no bound.

The save side was fixed separately. Saving now encodes and writes off the main thread. Bug
`20261122-browser-describe-reencodes-tabs-on-main-thread` records a related cost that the fix left in place.

## Design Decisions (Settled)

### Where the typed decode runs

Original question: how far the decode moves off the main thread. The candidates were the file decode only; the file
decode plus a nonisolated per-applet step through the `JSONValue` tree; that step decoding straight from the payload's
bytes; the typed decode on the main thread straight from bytes; and a cap on tabs per pane.

Decision: the launch reads and decodes the file off the main thread. Each applet type also gains a nonisolated step
that turns its description into a typed, `Sendable` restore value off the main thread, through its existing decode of
the `JSONValue` tree. The main thread then only builds the applet from that value. The launcher and the debug fixtures
follow the same contract.

Rationale: it leaves no decode on the main thread, so it meets ADR-08 for the decode, and it keeps one decode path.
The straight-from-bytes variant also leaves no decode on the main thread, but it adds a second path. Most applets
already decode in a pure static function, such as `TerminalDescription.decode`, so the step reuses it. Decoding from
bytes saves only off-main time, since the codec still builds the tree. Its second path is one that undo reopen would
not share. The other candidates leave a decode that grows with the tab count on the main thread. The cap does not bound
the file.

- The off-main step and the main-thread build are registered as one pair per applet type, so a type cannot have one
  without the other. The restorer closure captures main-actor services, so the off-main step cannot live in it. The
  step is a synchronous, nonisolated, `Sendable` function. Amended 2026-11-22; see Decision Log.
- The restore value holds nothing the build still decodes. It may carry parts of the payload's tree that the build
  adopts as they are, such as each browser record's tree, which UTERM-052 M2 reuses as the record's encoded form.
  Amended 2026-11-22; see Decision Log.
- A description whose off-main step or main-thread build throws becomes a placeholder that keeps its exact bytes, per
  ADR-06.
- The terminal's off-main step does no filesystem check. UTERM-050 moves the directory check into the session start.
- Undo reopen of a closed pane uses the same off-main step, started when the pane closes. See "Undo reopen prepares
  its restore value when the pane closes". Amended 2026-11-22 (addition); see Decision Log.

### The restore's view building stays outside this proposal

Original question: whether this proposal also bounds the restore's view building. The candidates were no addition, and
an addition that bounds the main thread's whole share of the restore, view building included.

Decision: no addition. This proposal moves the read and the decodes. Bug
`20261122-browser-tab-bar-builds-a-view-per-tab-on-main-thread` owns the browser's per-tab view and model work.

Rationale: the addition as framed cannot meet its goal. Nothing caps panes or windows, so a bound per applet still adds
up to no bound. Meeting it needs a restore that yields to the run loop between panes, which changes when commands can
arrive mid-restore. It also reaches the shared tab bar, which the terminal and the questions applet use. Those are
separate concerns with their own design calls.

Leaves undone: a launch that restores a very large browser pane still holds the main thread while the pane builds. The
tab bar builds one view per tab, `refresh` walks every tab to compute titles and the published list, and the init makes
one tab object per record. At 50,000 tabs the whole restoring init took about 11 s in a debug build. The bug tracks it.

### No window shows while the read runs

Original question: what the app shows while the read runs. The candidates were no windows until the layout is ready, a
placeholder window that is a real controller, a placeholder window outside the window set, and no window with a sign of
progress on the Dock tile.

Decision: no window opens until the layout is ready. The completion opens the saved windows on the main thread as soon
as the restore value arrives. This is today's behavior, except that the menus now open and Quit works during the read.
Every other command waits; see "User commands during the read replay as today's launch runs them".

Rationale: it is the plain behavior and adds no state. A message posted with no window open already waits and goes to
the first window shown, so nothing is lost. A placeholder that is a real controller would take those messages and any
pane the user opened, then lose them when it is replaced. Every placeholder shows only during the short read and then
freezes through the restore's main-thread build like any window. A sign of progress serves no named failure.

Leaves undone: no sign of progress shows during the read. The Dock stops bouncing when the launch hands off, so for
about a second at 50,000 tabs the app runs with no window. The restore's main-thread build that follows still freezes
the app. Bug `20261122-browser-tab-bar-builds-a-view-per-tab-on-main-thread` owns that.

### User commands during the read replay as today's launch runs them

Original question: what the launch does with user commands that arrive during the read. Routed opens already wait in
`LaunchOpenCoordinator`. An unbound `uniterm open` and an approved launch-sender open wait there too. The candidates
were queueing the other entry points with the routed opens and counting them as pending, letting them run and merging
the restore with what is open, refusing them until the launch finishes, and deferring them so each replays exactly as
the synchronous launch runs it today.

Decision: every command and entry point except Quit waits for the launch. That covers Cmd-N, a Dock click, File >
Open, Open With, Hide, Settings, Install Command Line Tool, Pending Requests, and Controllers & Permissions. They replay
in arrival order after the launch has made its own window decision and activated the app. Hide is the one exception.
It applies once after the other held commands have replayed. Nothing about them counts as
pending, so the default window decision is today's. Each replay reads the active controller and anchor when it runs,
not when it arrived. A queued Dock click tells AppKit it was handled. The deferral sits where the commands are
registered, so a menu click and a key equivalent wait alike. Quit runs at once; see Risks. Pane-scope and window-scope
commands and the command palette need a key window, so none of them can run during the read. Amended 2026-12-07; see
Decision Log.

Rationale: today's synchronous launch holds every input in the event queue until the restore ends. Replaying after the
launch reproduces each result, with one rule. Counting a queued File > Open as pending either stalls every later routed
open behind the open panel, or ends the drain at once so the fallback window opens anyway. Letting a command run during
the read lets the restored windows take key from it as they show. Typing in Settings, or a Return meant for Pending
Requests, then goes to a restored terminal and can run a command in the wrong shell. A Hide would be undone by the
launch's activate, and a modal panel such as Install Command Line Tool's would host the restore. A Dock click would add
a shell to the saved layout at every impatient launch. Refusing drops input that today's launch honors, and gives no
feedback. Quit stays live because the read has no bound, and the user must be able to leave the app during it.

Leaves undone: every command but Quit does nothing visible until the launch finishes, as today.

### The launch moves nothing aside until it commits

Original question: what happens to the notice that an unusable layout was moved aside when the user quits during the
read. The candidates were logging the notice and accepting that the user is not told, carrying the notice to the next
launch in a note file, holding the quit until a window shows the notice, and moving nothing aside until the launch
commits.

Decision: the off-main read reports an unusable file, or a launch at the crash bound, without moving anything. Once the
main thread has seen that no quit is pending, it moves the file aside and posts the notice. On the quit path the file
stays where it is. The next launch finds the same state and reports it again. The marker write stays off the main
thread, before the applets' typed decodes, so a payload whose decode crashes still counts toward the bound.

Rationale: the notice comes from what is on disk, so nothing extra is stored. A note file adds a stored contract whose
note can outlive the pruned file it names. Logging leaves the user unaware: the next launch starts fresh with no
explanation, and the kept file can be pruned after five later moves. Holding the quit shows the notice for one frame,
which tells the user nothing. The move is one rename and a prune of at most five files, which ADR-08 allows on the main
thread.

### Undo reopen prepares its restore value when the pane closes

Original question: whether undo reopen of a closed pane also leaves the main thread. "Where the typed decode runs" had
left it outside this proposal. The candidates were no addition; preparing the typed restore value at close, with a
pending pane for an early reopen; handing the typed value over at close from the applet's live state; a pending pane
at every reopen; deferring the window's commands during the decode; and a tab cap.

Decision: when a pane closes, its ledger entry starts the applet type's off-main step on the description, payload and
undo state both. A reopen whose value is ready runs only the main-thread build. A reopen whose value is not ready yet
waits for it on the main thread, then builds. No pending pane exists. Amended 2026-11-22 (addition); see Decision Log.

- The description stays in the entry. A step or build that throws becomes a placeholder that keeps its exact bytes, as
  at launch, and the reopen posts its warning as today.
- The entry's preparation result can be read on the main thread without a hop, so a reopen that arrives after the step
  has finished never waits.
- An entry the ledger evicts or clears, at a push past its depth or at a window close, releases its preparation.
- Everything else about reopen is today's: the exec declaration, the order of closes with the pane's closed tabs, the
  unsaved-work question, focus, and what scripts see.
- The off-main step is the same one the launch uses, extended to the undo state, so undo reopen and the launch share one
  decode path.

Rationale: only a reopen typed before the step finishes waits. That is most likely a Cmd-Shift-T right after an
accidental close of a large pane, typed during the close's own freeze or just after it. A reopen once the step has
finished decodes nothing on the main thread. A pending pane for the early case needed about ten new rules. It had to carry
the exec declaration, expose its closed tabs to keep undo order, report unsaved work, and define what keys, scripts,
and focus get. Each rule was a new way to lose data. It would cover only the decode, about 32 ms of payload round
trip at 10,000 tabs, with the undo state's decode unmeasured. The build that follows stays on the main thread: about
7 ms of tab objects and about 99 ms of title cleaning at the same count, with each record's tree adopted under
UTERM-052. Which side is larger is not measured. The typed handoff at close adds a third member to every applet
type that can drift from the normal decode, and it reopens from a value instead of from the description, against
ADR-05's "Undo reopens a closed pane from its description". No addition leaves the decode on every large reopen.

Costs: every close runs the step, even when the pane is never reopened. For a 50,000-tab browser in a debug build the
payload alone is about 160 ms of off-main work. The undo state, one WebKit history blob per tab, adds an unmeasured
decode. The ledger holds at most 20 entries per window, and each one gains its prepared value.

Leaves undone: an early reopen waits for the decode on the main thread. Reopen is still linear on the main thread after
the decode, in the tab objects, their adopted records, and their cleaned titles. UTERM-053 owns that. The close
that comes first is linear on the main thread too. Bug `20261122-browser-close-encodes-every-tab-history-on-main-thread`
tracks it. See ADR Deviations.

## Design Decisions (Open)

None.

## Risks

- **A decode that grows with the tab count stays on the main thread** — likelihood: low, impact: medium.
  An applet's off-main step could leave part of its decode in the main-thread build.
  Mitigation: M2 times the main thread's share of the read and the decodes at two tab counts, apart from view building.
  A release build of the package crashed the compiler during the review, so the review's numbers are from a debug
  build. Bug `20261122-optimized-build-crashes-compiler-in-status-queue` tracks the crash.
- **Quitting during the read** — likelihood: low, impact: medium.
  `readForLaunch` writes the launch marker after the file decode. A quit that ends the process between that write and the
  completion counts as a launch that never finished. `applicationWillTerminate` would also release the store on the main
  thread while `readForLaunch` may still run off it, and the store allows only `save` across threads.
  Mitigation: a quit that arrives during the read answers `terminateLater`. The completion sees the quit. It opens no
  window, moves nothing aside, replays no held command, and skips `launchFinished`, the activate, and the post-launch
  hooks. It puts the marker back to its count before this launch, releases the store, and lets the quit go on. A quit
  is not a crash, and it erases no count of real ones. The main thread never waits on the read. M2 checks it.
- **Quit waits out the read** — likelihood: low, impact: low.
  A quit or a logout during the read takes effect only when the read ends, which has no bound on a slow volume. Today
  the whole app is frozen for the same span, so it is no regression.
  Accepted: the main thread stays responsive, and the quit goes through as soon as the read returns.
- **The quit-confirmation fix touches the same handler** — likelihood: medium, impact: low.
  Bug `20261122-quit-skips-unsaved-work-when-nothing-runs` changes `applicationShouldTerminate`'s guard. The read's
  quit branch must sit ahead of it, since no window is open to ask about.
  Mitigation: M2's quit checks run against whichever handler is in place.
- **UTERM-050 changes the same terminal restore init** — likelihood: medium, impact: low.
  UTERM-050 is accepted and moves the terminal's directory check into the session start. Either may land first.
  Mitigation: the terminal's off-main step does no filesystem check, which M2 checks. That holds whichever lands first,
  as UTERM-050's own Impacts entry says.
- **The post-launch steps run before the layout is up** — likelihood: medium, impact: medium.
  `launchFinished`, the palette sync, `NSApp.activate`, the debug error post, and the questions hook follow `launch`
  in `applicationDidFinishLaunching`.
  Mitigation: M2 moves each one to the completion, and the `LayoutPersistence` tests move to the async API.

- **UTERM-052 M2 lands after M2** — likelihood: medium, impact: low.
  M2's restore value carries each browser record's tree for UTERM-052 M2 to adopt. Before UTERM-052 M2 lands, the
  browser keeps no encoded record, so nothing adopts the tree.
  Mitigation: M2's tree check applies once UTERM-052 M2 has landed. Either may land first.
- **An early undo reopen deadlocks on its own step** — likelihood: low, impact: high.
  An early reopen waits for the pane's preparation on the main thread. A step that ever hops to the main actor, or runs
  on a pool the waiting thread starves, never finishes, and the app hangs.
  Mitigation: the registered step is a synchronous, nonisolated, `Sendable` function, so it cannot await the main actor.
  M2 checks the registration's type. The preparation starts on a non-main executor at user-initiated priority or above,
  so it never queues behind the main actor or low-priority work. M3's held-step check runs through the production spawn
  path.

## Milestones

### M1: User commands wait for the launch

**Status:** DONE

The deferral lands first, so the async read never ships without it. While the launch is synchronous, nothing arrives
early, and the deferral is inert in the app.

- Every command and entry point but Quit that arrives before the launch finishes replays after it, in arrival order,
  except Hide, which applies once after the others replay. The deferral lives in WindowKit, and a package test drives
  each entry point through it before `launchFinished`. The app delegate only forwards. Amended 2026-12-07; see Decision
  Log.
- Held commands replay after the launch activates the app. A held Hide leaves the app hidden once the windows are up.
  So does a Hide from outside the app during the read, such as the Dock menu's
- A replay reads the active controller and anchor when it runs. A File > Open replayed after a restore shows its panel
  as a sheet on the active window, and the file lands beside the active pane
- A Finder open queued at launch and a Cmd-N held during it end with the file placed as today's launch places it
- A fresh launch with a Cmd-N held during it ends with the default window and the Cmd-N window. A restored launch with a
  Dock click held during it ends with only the saved windows
- A held Dock click tells AppKit it was handled
- A held command counts as no pending open. The default window decision is unchanged
- The launch paths that open no saved layout, a missing layout folder, a lock that cannot be taken, and a second
  instance, each replay held commands and routed opens
- Quit runs at once before the launch finishes

**As built:**

- The deferral is `LaunchGate` in WindowKit. The registry holds an app-scope command's ID where menu clicks and key
  equivalents meet it, and the replay runs it through the active window. Pane and window commands are not held, since
  no window is key during a launch.
- The gate owns the order of the finish. `finish` activates the app, then replays the held items in arrival order. The
  delegate only calls it, where it activated before. The registry owns the replay closure and reads the menu's runner
  when a command replays, so the gate and the menu can be wired in either order.
- A held Hide, and a Hide from outside the app seen through `NSApplication.didHideNotification`, apply once after the
  whole replay. Settings, Controllers & Permissions, and the open coordinator's `bringForward` each call
  `NSApp.activate()`, which unhides a hidden app. A Hide replayed at its arrival position would be undone by a later
  command.
- The delegate's early-open array moved into the gate, which hands those opens to the coordinator when it connects.
- The Quit command gained a hook in the app command hooks, so a package test never terminates the test runner. The
  default is the same call as before.
- A command that arrives during the replay goes to the end of the line.
- The placement check compares one launch run twice: Cmd-N pressed just after the launch, and Cmd-N held. The first run
  is a model of today's order. In the real app a Finder open's drain starts as a task when the launch finishes, and
  whether it runs before or after the next event is not settled by package tests.
- The lock that cannot be taken and the second instance run the real layout object. The missing folder is the
  delegate's own branch, so its test models that branch with the same calls and cannot prove the delegate takes it.
- The status bar's `onCommand`, `onActivate`, and `onDismiss`, and the palette's `attempt`, reach app-scope commands
  without the gate. Each needs a live window, which cannot take events before `finish` while the launch is
  synchronous. The async launch must open its windows and finish the gate in one main-actor turn, or gate those paths.
- No bugs found.

### M2: The launch reads and decodes off the main thread

**Status:** DONE

- `beginLaunch`'s read and file decode, and each applet's typed decode, run off the main thread. No `LayoutCodec.decode`
  or `decoded(as:)` runs on the main thread at launch. No successfully prepared restore value holds a `JSONValue` that
  the build decodes. Once UTERM-052 M2 has landed, a restored browser takes each record's encoded form as UTERM-052
  M2's restore check states, and this milestone's restore value carries the tree it needs. A description whose
  off-main step failed reaches the main thread as itself, for its placeholder. The main thread only builds applets from
  their restore values and opens the windows
- The launch marker is written before the applets' typed decodes run. A layout at the codec's deepest nesting decodes on
  the thread the launch uses
- Each applet type registers its off-main step and its main-thread build as one pair. The launcher and the debug
  fixtures follow the same contract. A type with only one of the two cannot be registered, and the step's type is a
  synchronous, nonisolated, `Sendable` function, so an `async` step does not compile. Review of each registered step
  finds no synchronous hop to the main thread, such as `DispatchQueue.main.sync`
- A description whose off-main step throws, and one whose main-thread build throws, each restore as a placeholder that
  keeps its exact bytes. A save then writes those bytes back unchanged
- The terminal's off-main step does no filesystem check
- Undo reopen of a closed terminal or browser pane restores it as before, with its closed-tab history
- `launchFinished`, the palette sync, `NSApp.activate`, the debug error post, and the questions hook run in the
  completion, after the windows open. The launch marker is cleared only after the launch finishes
- An unusable layout, and a launch at the crash bound, move the file aside only once the launch commits. A quit during
  such a read leaves the file in place, and the next launch reports it
- A move that fails at commit leaves saving off and the file untouched. At the crash bound, the marker drops to 1 only
  after the move succeeds
- A copy kept aside after windows fail to reopen is made off the main thread. It finishes before any save can replace
  `layout.json`, and before a quit releases the store
- A quit during the read answers `terminateLater`. With a Cmd-N held and a routed open queued, it ends with no window
  opened, no file moved, `layout.json` byte for byte unchanged, and the marker at its count before the launch. A second
  quit during the read neither cancels nor repeats the first. A package test holds the read open and quits
- The main thread's share of the read and the decodes, timed apart from view building, does not grow between a
  5,000-tab and a 50,000-tab browser layout. The timings are recorded in the As built block
- The menu bar responds while a held read runs. A UI test holds the read through a `UNITERM_TEST_HOLD_LAYOUT_READ`
  debug hook and opens the app menu. A second run quits during the held read: the process exits, and `layout.json` is
  byte for byte unchanged

**As built:**

- The pair is `AppletRestoration` in AppletKit. Its init takes a `@Sendable` synchronous step to a `Sendable` value and
  a `@MainActor` build from that value, so a type cannot register half of it and an `async` step does not compile.
  `AppletRestorers` holds the pairs by type ID. `prepare` never throws. A step that throws, and a type with no pair,
  give a `PreparedApplet` whose build throws that error, and the host keeps the description's bytes in a placeholder.
  The build closure is main-actor isolated, so the compiler treats it as `Sendable` and lets only the main actor call
  it. It may capture main-actor services that are not `Sendable`. No `@unchecked` wrapper is needed.
- Every applet type registers a pair with a static `restoration` factory. The terminal's value is the decoded
  description and the closed tabs, with no filesystem check. The browser's value carries each record's `JSONValue`
  tree in `recordTrees`, and nothing adopts the trees yet, since UTERM-052 M2 has not landed. The map viewer's step
  decodes the unsaved pins' base64 document. The text viewer's step decodes the inline undo part. The launcher
  registers from WindowKit, which adds it to the app's restorers. The debug fixtures register through
  `AppletFixtures.restorations`. Each applet's `init(restoring:)` stays as the step followed by the build, so the
  applet tests that call it are unchanged. A review of every step found no `DispatchQueue.main.sync` or other
  synchronous main-thread hop.
- `LayoutStore.beginLaunch` is gone. `readForLaunch` runs off the main thread in this order: read the marker, read the
  file, decode it, write the marker, call a hook, then prepare every pane. It moves nothing. The main thread's
  `commitMoveAside` moves an unusable file or a file at the crash bound and returns the notice. `abandonLaunch` puts the
  marker back to its earlier count. A failed move for an unusable file does the same. At the crash bound a failed move
  leaves the marker as it was, so the next launch reaches the bound again, and a move that works writes 1.
- `LayoutPersistence.launch(hasPendingOpen:completion:)` takes the lock on the main thread. The read runs on a `Thread`
  whose stack is the larger of the main thread's and 8 MiB, at user-initiated priority. The commit runs back on the
  main thread. It opens the restored windows and calls the completion in one main-actor turn, with no suspension
  between, so the status bar's and the palette's paths into app commands cannot reach a window before the gate
  finishes. A test queues a block while the first restored window builds and sees it run after the completion. The
  completion runs at once on the paths that never read. The marker clears in a main-queue hop after the completion.
- The app delegate's completion runs `launchFinished`, the palette sync, the gate's finish, which activates and
  replays, the debug error post, and the questions and browser hooks. The no-layout-folder branch runs them directly.
  `applicationShouldTerminate` asks `requestQuit` first and answers `terminateLater` for the first quit during the
  read. A second request through `requestQuit` answers
  `terminateLater` too and stores no second reply. A package test owns that contract.
  At the AppKit level, two UI runs showed more. A second Cmd-Q while the first `terminateLater` was pending reached
  the app, which dequeued it, and then ended the process at once. The delegate was not called again, the launch did not
  end, and no crash report was written. So the delegate's repeat branch is not what a repeat key reaches. Cmd-Q goes
  through the Quit menu item to `NSApp.terminate`, and the launch gate does not hold it. `UnitermApplication` now
  overrides `terminate(_:)` and drops a call while `LayoutPersistence.isHoldingQuit` is true, so no route to
  `terminate(_:)` can end the process while the read runs. The first quit still goes through
  `applicationShouldTerminate`. The reply clears the hold before it runs, so a terminate that the reply starts is not
  dropped. Whether every quit Apple event, such as a logout's, passes through `terminate(_:)` rests on AppKit's
  routing, which is not documented here. In the debug hold hook, the first quit the hold answers writes
  `<release file>.quit-1`, so a UI test waits for the app to take it before it sends the repeat key.
- The kept-aside copy goes on the saver's write queue before saving turns on, so it finishes before any save and before
  `saveForQuit` releases the store. Its notice names the copy, so it posts once the copy is made.
- `UNITERM_TEST_HOLD_LAYOUT_READ` is a debug hook that holds the read, after the marker write and before the steps,
  until the file it names exists. A dispatch source on the file's folder wakes the wait.
- Timings, from a debug build over a browser pane with a stub build, so view building is not counted. At 5,000 tabs the
  off-main read, decode, and step took 114 ms, and the main thread's commit took 47 ms. At 50,000 tabs they took 1,030
  ms and 35 ms. The main thread's typed decodes were 0 at both sizes. The decode probe counts `decoded(as:)`, each
  step, and the layout decode on the main thread, in debug builds only.
- Undo reopen ran the step and the build back to back on the main thread until M3 moved the step.
- The package tests are `LaunchReadTests`, `AppletRestorationTests`, the new cases in `LayoutStoreTests`,
  `LayoutSaverTests`, `LaunchGateTests`, `TerminalReopenTests`, and `BrowserLazyRestoreTests`. The three UI tests are in
  `LayoutUITests`. They cover the menu bar while the read is held, a quit during it, and a repeated Cmd-Q after it that
  must not end the process before the release. All three ran and pass. The menu bar responds during a held read. A quit
  during the held read exits with `layout.json` unchanged. A repeated Cmd-Q still ends in the first quit. The repeated
  Cmd-Q test found that a second terminate ended the process at once, which the `terminate(_:)` guard fixes. A probe
  assertion of zero main-thread decodes across the real build of the browser, terminal, and
  text viewer pairs sits in their own test targets. The probe counts only its three entry points, so a build that made
  its own decoder on the main thread would not show.
- Bug found: a restored terminal's build still reads and deletes its scrollback files on the main thread. It is filed
  as `20261207-terminal-restore-reads-scrollback-files-on-main-thread`.

### M3: Undo reopen prepares its restore value when the pane closes

**Status:** DONE

It builds on M2's off-main step and main-thread build pair.

- A pane close starts the applet type's off-main step on the closed description, payload and undo state both. That
  includes a pane closed because its applet ended. No prepared value holds a `JSONValue` the build decodes, the undo
  state included. The map viewer's base64 document decode is part of the step
- The preparation starts on a non-main executor at user-initiated priority or above, and captures no controller. A
  package test counts the main thread's typed decodes, `decoded(as:)` and the step, through a test hook. The close's
  own `describe()` encode is not counted. A close runs none, and a reopen whose step has finished runs none and never
  waits
- The prepared result sits behind a lock in a reference type, so a copy of the ledger's entries reads the live result
- A reopen whose step is held open blocks until it finishes, then builds the applet in the closed pane's place, with
  focus on it, as today. The test holds the step through the production spawn path. It releases the hold off the main
  thread once the main thread signals that it waits, with no sleep. No decode runs on the main thread in this case.
  The block is not a nested run loop: a second Reopen Closed, a close, and a script message sent during it run only
  after the build
- Reopen checks the fit before it waits, as today. An entry that does not fit, or whose insert fails, keeps its
  preparation for a later reopen
- An undo state that fails to decode stays non-fatal, as today. Only a payload that fails gives a placeholder
- A description whose type has no registered step reopens as a placeholder that keeps its bytes
- A reopened terminal or browser pane keeps its closed-tab history. With a tab closed after the pane, undo order is
  today's
- A pane with an exec declaration keeps it through a close, a reopen, and a save
- A dirty map viewer closed with Don't Save reopens dirty, and a quit then asks about it
- A step or build that throws during an undo reopen gives a placeholder that keeps the description's exact bytes, and
  posts the restore warning
- An entry evicted past the ledger's depth, and the entries of a closed window, drop their prepared values. A test
  holding a weak reference to the entry's result box sees it freed, both while its step is still held and after its
  step has ended. Amended 2026-12-07; see Decision Log
- The main thread's decode time for an undo reopen whose step has finished does not grow between a 5,000-tab and a
  50,000-tab browser pane with history. The timings, the step's off-main time per close, and the undo state's decode
  time are recorded in the As built block

**As built:**

- Each closed pane's ledger entry holds a box for its prepared applet. Every copy of the entry reads the same box, and
  entries compare equal only when they share it. A pane closed because its applet ended starts its step too. A
  launcher's pane has no entry and starts nothing.
- The step runs on a thread of its own for each close, with the launch read's stack size and user-initiated priority. It
  captures the description, the restorers, and the box weakly, never a controller. A box the ledger dropped is freed at
  once, and a step that has not begun is skipped. The thread is made with `pthread_create`, whose result is checked. A
  thread that cannot be made leaves the step to the first reopen, which runs it on the main thread. `Thread.start`
  reports no failure, so a waiter could otherwise block for good. See the Decision Log entry on the thread per close.
- The thread count is not bounded. A window that closes many panes at once starts that many threads, each with an 8 MiB
  stack reserved. The user has not been asked about a cap or a pool, so none exists. That is a design call left open.
- A reopen keeps its order: the fit check, then the wait, then the build. The wait blocks on a condition and is not a
  run loop. An entry that does not fit keeps its box. So does an entry whose insert fails. A test makes the insert fail
  by shrinking the window inside the build, which is how a layout change between the check and the insert looks.
- The four applet steps already read their undo state, so none needed new code. The terminal and the browser take theirs
  by a typed cast. The text viewer decodes its inline undo, and the map viewer decodes its base64 document. Both are in
  the step, and both are forgiven when they fail.
- The map viewer's build does not parse the unsaved document on the main thread. It stores the bytes and schedules a
  read that runs off the main thread. The lookahead's concern is refuted, and no bug is filed.
- Bug `20261122-undo-reopen-decodes-pane-on-main-thread` is fixed. The tab objects, adopted records, and views still
  build on the main thread. UTERM-053 and bug `20261122-browser-tab-bar-builds-a-view-per-tab-on-main-thread` own that.
- Retention: each ledger entry now holds the typed value beside the description. For the browser, the value shares the
  payload's record trees and the history blobs with the description, and holds only the decoded tab list of its own. A
  malloc measurement at 50,000 tabs put that at about 7 MB, under 1% of the description's tree. The measurement's absolute
  size for the tree looks inflated by encoder garbage, so only the ratio is claimed. No bug is filed for it.
- Timings, from a debug build over a browser pane with 512 bytes of history per tab and a stub build. At 5,000 tabs the
  close took 2 ms on the main thread, the step 15 ms off it, and a reopen after the step 11 ms on the main thread. At
  50,000 tabs they took 2 ms, 136 ms, and 10 ms. The same step with no history took 20 ms and 168 ms, so the history
  costs nothing the timing can see. The browser's undo part is a typed cast, so its decode time is zero. The main thread's
  typed decodes were 0 at both sizes. The 10 ms reopen is the stub build and the pane insert.
- The held-step test queues a second Reopen Closed, a close, and a main-actor task while the main thread waits. Each ran
  after the build. The task stands in for a script message, and no message goes through the script host.
- The closed-tab history of the real terminal and browser pairs is checked through the prepared path by those applets'
  own tests. The window-level tests use a fake applet for the same history. No test sends the real applets through the
  window's ledger.
- The regression tests were run with the reopen passing no prepared value, as the code did before M3. Three failed for
  the reasons they name: the reopen decoded on the main thread, the step ran on it, and the main thread never waited.
- Divergence: the release check now covers a held step and an ended one. See the Decision Log entry on the check.
- No UI test changed.

## Decision Log

- 2026-11-22: Drafted from the bug report, after bug triage confirmed the bug by reading the code.
- 2026-11-22: Revised after design critique. The restore's typed decode was folded into the first question. It had
  been a separate question about the cost of building panes. The routed-open ordering question was replaced by the
  question about other entry points, because its candidates were all current behavior. The "default window plus saved
  layout" option was dropped from the display question. It grows the layout by one window per launch, and it opens a
  shell beside a routed pane.
- 2026-11-22: Review start: 0 milestones, 0 settled decisions, 3 risks, no `**Live after:**` lines or row gates, no
  out-of-scope statements; the user asked for an autonomous review of the three open questions. Baseline is the commit
  "Revise UTERM-051 after design critique".
- 2026-11-22: Correction of fact (autonomous): the layout file never writes or reads an applet's undo state. Motivation
  said the browser's restoring init decodes "on its payload and on its undo state". The cap option said "each tab's undo
  state carries WebKit history of any size". Both now say what the file holds.
- 2026-11-22: Measured the restore's split for one browser pane in a throwaway package test, debug build. Records had
  70-byte URLs and 50-character titles. At 10,000 tabs, 1.5 MB of payload: the payload's `JSONValue` tree 195 ms, the
  `decoded(as:)` round trip 32 ms, a typed decode straight from bytes 13 ms, the tab objects 7 ms, the titles 99 ms, the
  tab bar's first update 1,187 ms, a second update 64 ms, and the whole restoring init 1,809 ms. At 50,000 tabs, 7.9 MB:
  the tree 967 ms, the round trip 160 ms, the straight decode 68 ms, and the whole restoring init 10,981 ms. The init
  grows about linearly. A release build crashed the compiler, so no release numbers exist. Filed bug
  `20261122-browser-tab-bar-builds-a-view-per-tab-on-main-thread`. Correction of fact: the risk said the read-only
  option "leaves a decode of about the same size on the main thread", and Motivation said the round trip's "cost has not
  been measured". The round trip is about a sixth of the tree build. Question 1's candidates were restated as five
  distinct options, and the question about the restore's view building was added.
- 2026-11-22: The launch decodes each applet's typed payload off the main thread, through a nonisolated per-applet step
  that reuses the existing decode of the `JSONValue` tree. Converged in 1 pass (autonomous).
- 2026-11-22: The restore's view building stays outside this proposal, and the tab bar bug owns it. Converged in 1 pass
  (autonomous).
- 2026-11-22: No window shows while the read runs. Converged in 1 pass (autonomous).
- 2026-11-22: User commands during the read replay as today's launch runs them, with nothing counted as pending.
  Converged in 1 pass (autonomous). The recommendation moved from queueing them as pending once the critique showed
  the pending count fails for File > Open, and that deferral alone reproduces today's results. Correction of fact: the
  question said "Scripts are not affected. They need an existing controller". An unbound `uniterm open` needs none, and
  it already waits in the coordinator.
- 2026-11-22: Drafted two milestones (autonomous). The command deferral comes first, so the async read never ships
  without it. The quit-during-read risk is mitigated by answering `terminateLater` and clearing the marker in the
  completion (autonomous). The read-only risk was restated, since no settled option keeps a decode on the main thread.
- 2026-11-22: The whole-proposal review found that letting Settings, Hide, and the other app commands run during the
  read contradicts the deferral decision's own rationale. A restored window takes key from them as it shows. The
  decision now defers every command but Quit. It said before: "Every other command runs at once: Quit, Hide, Settings,
  Install Command Line Tool, Pending Requests, and Controllers & Permissions." Converged in 1 pass (autonomous).
- 2026-11-22: Growth check: the review's changes added four special cases that serve one requirement, that Quit works
  during the read. They are the Quit exemption from the deferral, the quit branch in the completion, moving a file aside
  only at commit, and restoring the marker's count on quit. Asked the user, who kept the requirement with those cases.
- 2026-11-22: The launch moves nothing aside until it commits, so a quit during the read loses no notice. Converged in 1
  pass (autonomous). The recommendation moved from logging and accepting the loss once the critique showed the kept file
  can be pruned before the user ever learns of it.
- 2026-11-22: The quit mitigation now puts the marker back to its count before the launch instead of clearing it, so a
  quit erases no count of real crashes (autonomous). The risk said a quit during the read counts toward the bound. Only
  a quit after the marker write does, and the marker is written after the file decode. Routed the review's
  implementation findings to M1 and M2 checks. Replaced the check "the first window opens no later than the synchronous
  launch's first window", which nothing could verify once the synchronous path is gone. Added the risks that Quit waits
  out the read and that the quit-confirmation bug fix touches the same handler.
- 2026-11-22: The re-check pass converged. Routed four checks: a failed move at commit, the order of the kept-aside copy
  against the first save, a quit during a held read in the real app, and a Hide from outside the app.
- 2026-11-22: The ADR check found no conflict in settled text. Its possible ADR-02 clash, a window opened during the
  read reusing node IDs, does not hold: each window's tree has its own ID allocator, and a new window starts its own, as
  Cmd-N does today (autonomous).
- 2026-11-22: Risk review added the risk that UTERM-050 changes the same terminal restore init (autonomous). No risk is
  high in both likelihood and impact, and no decision is a one-way door.
- 2026-11-22: ADR candidate (cuts across the system): restoring a pane decodes its saved description off the main
  thread, and the main thread only builds from typed values. Declined: applies ADR-08 "The main thread never waits on
  work whose duration uniterm does not bound."
- 2026-11-22: Review gate: nothing was asked. No decision was contested, and no addition was kept.
- 2026-11-22: Accepted.
- 2026-11-22: Wording corrections after acceptance, with no change in behavior. "No window shows while the read runs"
  said "with the menu bar and the Dock now responsive during the read". A Dock click now waits with the other commands.
  "Where the typed decode runs" said it is "the only candidate that leaves no decode on the main thread". The
  straight-from-bytes variant leaves none too. M2's check said "no restore value holds a `JSONValue`". A failed
  description reaches its placeholder as itself. The gate entry said "kept all", though no gate question was asked.
  Linked bugs `20261122-undo-reopen-decodes-pane-on-main-thread` and
  `20261122-optimized-build-crashes-compiler-in-status-queue`.
- 2026-11-22: Opened the question of whether undo reopen also leaves the main thread, at the user's request after bug
  triage found no proposal that owns it. It is a scope addition. "Where the typed decode runs" still says undo reopen is
  outside this proposal, and stays as written until the user settles the question. Candidates only so far.
- 2026-11-22: Revised the undo reopen question after design critique. Struck the claim that UTERM-052 changes when the
  payload is ready; it keeps `describe()` synchronous. The cap's stated reason was the launch's, "a cap does not bound
  the file", and reopen reads no file. Preparing at close now says what an early reopen does. Added the typed handoff at
  close. Stated that reopen stays linear on the main thread under every candidate, and what no addition leaves undone.
- 2026-11-22 (addition): Undo reopen prepares its restore value when the pane closes, with a pending pane for a reopen
  that arrives before the value is ready. The user chose it over no addition, the typed handoff at close, and a pending
  pane at every reopen. "Where the typed decode runs" said before: "Undo reopen of a closed pane runs both steps
  synchronously on the main thread. Its decode stays there and grows with the pane's tab count. Undo reopen is outside
  this proposal, which covers the launch." Added M3 for it.
- 2026-11-22: Review start: 3 milestones, 6 settled decisions, 6 risks, no `**Live after:**` lines or row gates; one
  out-of-scope statement removed by the undo reopen addition. The user asked for a focused review of the undo reopen
  decision and M3: a design critique of the pending-pane rules and an ADR check. Baseline is the commit "Settle
  UTERM-051's undo reopen: prepare the restore value at close".
- 2026-11-22: The ADR check found UTERM-051 had no ADR Deviations section, though the launch restore and undo reopen
  stay linear on the main thread. Added the ADR-08 entry. It also found that "No window shows while the read runs"
  misread ADR-08. Correction of fact: that rationale said "ADR-08 asks for a pending state only for results that depend
  on outside work, and a local read is not." ADR-08 names outside work as a case that needs a pending state. It does not
  limit pending states to it. The decision stands on its other reasons, so the sentence was struck.
- 2026-11-22: Growth check (addition): the critique showed the pending pane needs about ten new rules. It loses the exec
  declaration on save or re-close, skips its closed tabs in undo order, and skips the unsaved-work question on quit. It
  also leaves typed keys, script type and replies, and readiness undefined. All of it guards a decode of about 32 ms at
  10,000 tabs, before about 200 ms of build that UTERM-053 leaves on the main thread. Correction of fact: the question
  text said "After UTERM-053, the decode is the largest cost left in reopen". UTERM-053's log puts each tab's encoded
  record at about 20 µs. The user narrowed the requirement: an early reopen waits for the decode on the main thread,
  and no pending pane exists. The decision said before: "A reopen before it finishes inserts a pending pane in the
  closed pane's place, which swaps in the built applet when the value arrives." Rewrote M3 to match, with checks for
  exec, undo order, unsaved work, the restore warning, release on eviction, and the undo state's decode.
- 2026-11-22: The re-check found that M2's rule "no successfully prepared restore value holds a `JSONValue`" conflicts
  with accepted UTERM-052 M2, which has the restore reuse each stored record's tree with no encode. The user narrowed
  UTERM-051's rule: the restore value holds nothing the build still decodes, and may carry parts of the tree the build
  adopts as they are. UTERM-052 is not amended. "Where the typed decode runs" gained that bullet, and one saying the
  step is a synchronous, nonisolated, `Sendable` function. Correction of fact: the growth-check entry above called the
  claim "After UTERM-053, the decode is the largest cost left in reopen" wrong. It was right once the tree is reused.
  The "about 200 ms" build figure held only under UTERM-051's unnarrowed rule. The user saw the corrected numbers and
  kept the early wait.
- 2026-11-22: The re-check found the ADR-08 deviation cited only the local-work principle. The early wait also departs
  from "The main thread never waits on work whose duration uniterm does not bound" and "A design that must wait on the
  main thread names the bound that keeps the wait short". The entry now names both, states the wait's bound, links the
  deadlock risk, and records the user's acceptance of each part. The risk's mitigation said the paired registration
  "already requires" a nonisolated step, which M2 did not say. M2 now checks it. Routed the re-check's implementation
  findings to M3: the executor and priority, the locked result, the true block, the fit check, non-fatal undo-state
  failures, panes closed when their applet ends, unregistered types, focus, and release through a weak reference.
- 2026-11-22: The second re-check converged, with no design-level finding. Correction of fact: the entry above said
  the claim "After UTERM-053, the decode is the largest cost left in reopen" "was right once the tree is reused". That
  is not shown. The same measurement put title cleaning at about 99 ms at 10,000 tabs, and the undo state's decode is
  unmeasured. The rationale's "That is most of a large reopen's remaining cost" was struck for the same reason. The
  user's choice to keep the wait does not depend on it. Correction of fact: the ADR-08 deviation said "The user accepted
  the restore's linear build on 2026-11-22, in UTERM-053's review" for the terminal too. UTERM-053's acceptance covers
  only the browser, and it left the terminal out of scope. The rationale now says a reopen typed before the step
  finishes waits, not only one typed during the close's freeze. Routed four checks: M2's tree reuse waits on UTERM-052
  M2 and defers to its wording, review finds no synchronous main hop in a step, M3's hook counts only typed decodes,
  and the weak reference holds the result box.
- 2026-11-22: The user accepted the ADR-08 deviation for the terminal's restore, which makes one tab per stored tab on
  the main thread at launch and at undo reopen. It is today's behavior.
- 2026-11-22: Review gate: the user narrowed undo reopen to an early wait with no pending pane, narrowed the restore
  value's rule to keep UTERM-052 M2's tree reuse, kept the early wait after the corrected numbers, and accepted the
  terminal's deviation. Status stays accepted.
- 2026-11-22: Scheduled as UTERM-051 M1-M3 in queue.md.
- 2026-12-07 (autonomous, work-queue best guess): Best guesses made while building M2, with no question asked. The read holds after the marker write and
  before the steps, so a quit test exercises the marker restore. A launch that finds an unusable file and fails to move
  it puts the marker back to its earlier count. The release file is watched with a dispatch source. A second quit
  request during the read answers `terminateLater` and stores no second reply. An earlier choice, `terminateCancel`,
  could have cancelled the pending first quit. Two UI runs later showed a second Cmd-Q ended the process
  without reaching the delegate. `UnitermApplication.terminate(_:)` now drops a terminate while a quit is held. None of them changes a settled decision.
- 2026-12-07 (autonomous, work-queue best guess): Hide is the one held command that does not replay in arrival order. It applies once after the other held
  commands replay. The settled decision "User commands during the read replay as today's launch runs them" said before:
  "They replay in arrival order after the launch has made its own window decision and activated the app." M1's first
  check said before: "Every command and entry point but Quit that arrives before the launch finishes replays after it,
  in arrival order." The review traced why a Hide in its arrival position fails: Settings, Controllers & Permissions,
  and the open coordinator's routed opens each call `NSApp.activate()`, and activating a hidden app unhides it. A later
  held command would undo the Hide, and M1's check "A held Hide leaves the app hidden once the windows are up" would
  fail. A Hide from outside the app already applied once at the end, so both now behave alike. This is a best guess
  made in the run, with no question asked. The decision carries no `**Decided by:**` line, so no user decision is
  amended.
- 2026-12-07 (autonomous, work-queue best guess): Best guesses made while building M3, with no question asked. The
  step runs on one thread per close, not on a shared serial worker, a dispatch queue, or a detached task. A shared
  worker would make a reopen wait out the backlog of earlier closes. A dispatch queue and a detached task cannot set a
  stack size, and the step decodes recursively. The thread is made with `pthread_create` and not `Thread`, so a failed
  start is seen and the first reopen runs the step on the main thread instead of waiting forever. The thread count has
  no cap, and a cap or a pool is a design call left to the user. The box is one condition and a stored result, because
  an unfair lock cannot be waited on. The step holds the box weakly, so a dropped entry frees its box at once and a step
  that has not begun is skipped. The ledger entry compares the box by identity. The step starts after `describe()`
  returns, so the close's own encode stays on the main thread, which bug
  `20261122-browser-close-encodes-every-tab-history-on-main-thread` tracks. The wait hook is a debug-only static. The
  map viewer's unsaved-document parse is not on the main thread, so no bug was filed. None of them changes a settled
  decision.
- 2026-12-07 (autonomous, work-queue best guess): M3's release check said before: "A test holding a weak reference to
  the entry's result box sees it freed once its step ends." It now says the box is freed both while its step is held and
  after it has ended. The step holds the box weakly, so the box is freed when its entry leaves the ledger, whether the
  step still runs or not. The ended case is checked with a signal that the step's thread block has returned, so no weak
  read races the step's last store. The check carries no `**Decided by:**` line.

- 2026-12-08: Correction of fact: the risk "Quitting during the read" named `beginLaunch`, which M2 replaced with
  `readForLaunch`. It said "`beginLaunch` writes the launch marker after the file decode" and "while `beginLaunch` may
  still run off it". Both now name `readForLaunch`. M2's As built block said "The UI tests were built and not run." The
  three `LayoutUITests` for the held read ran and pass, so the block now says so. No decision changed.
- 2026-12-08: Implemented. Every milestone is `DONE`.

## References

- ADR-08: UI responsiveness
- Bug `20261122-layout-launch-read-runs-on-main-thread`
- Bug `20261122-layout-save-runs-on-main-thread`, fixed
- Bug `20261122-browser-describe-reencodes-tabs-on-main-thread`
- Bug `20261122-browser-tab-bar-builds-a-view-per-tab-on-main-thread`
- Bug `20261122-undo-reopen-decodes-pane-on-main-thread`
- Bug `20261122-optimized-build-crashes-compiler-in-status-queue`
