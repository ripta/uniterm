import AppKit
import DirectoryResolution
import StatusKit
import Theme

/// One slot an applet fills in the status bar, such as a mode or a line and column.
public struct AppletSegment: Sendable, Equatable {
  public enum Style: Sendable, Equatable {
    case normal
    case emphasized
    case warning
    case error
  }

  public var symbolName: String?
  public var text: String?
  public var style: Style

  public init(symbolName: String? = nil, text: String? = nil, style: Style = .normal) {
    self.symbolName = symbolName
    self.text = text
    self.style = style
  }
}

/// A question an applet asks the user. The host shows it, names the pane, and returns the answer.
public struct AppletConfirmation: Sendable, Equatable {
  public var title: String
  public var detail: String
  public var confirmTitle: String
  public var cancelTitle: String

  /// What in the pane asks, such as the tab a request came from. The host names it in place of
  /// the applet's title, which follows the selected tab. Nil names the applet.
  public var subject: String?

  /// True when the detail already names what asks, so the host adds no pane name before it. A
  /// question about closing tabs does, since each of its sentences names its own tab.
  public var namesItsAsker: Bool

  public init(
    title: String, detail: String, confirmTitle: String, cancelTitle: String,
    subject: String? = nil, namesItsAsker: Bool = false
  ) {
    self.title = title
    self.detail = detail
    self.confirmTitle = confirmTitle
    self.cancelTitle = cancelTitle
    self.subject = subject
    self.namesItsAsker = namesItsAsker
  }
}

/// A permission an applet asks the user for on behalf of programs in a pane. The user may allow
/// the one request, allow requests of the same kind for the rest of the session, or deny it.
public struct AppletPermissionRequest: Sendable, Equatable {
  public var title: String
  public var detail: String

  /// What in the pane asks, as for a confirmation.
  public var subject: String?

  /// The session button says exactly what it covers, such as every program in one terminal tab.
  public var sessionTitle: String

  /// What one denial covers, such as reads in one tab under one control generation. Requests with
  /// the same scope from the same pane share one question, and after a denial they are refused
  /// without one until the user asks to be asked again. Nil asks each request on its own.
  public var scope: String?

  public init(
    title: String, detail: String, subject: String? = nil, sessionTitle: String,
    scope: String? = nil
  ) {
    self.title = title
    self.detail = detail
    self.subject = subject
    self.sessionTitle = sessionTitle
    self.scope = scope
  }
}

/// The user's answer to a permission request.
public enum AppletPermissionAnswer: Sendable, Equatable {
  case deny
  case allowOnce
  case allowForSession
}

/// Carries one outcome to the user, whether or not the window that started the work is still open.
/// While the pane's window is open, the outcome reaches that window as the pane's own notice. Once
/// the window has closed, it shows on the bar of the active window, or in an alert when no window is
/// open. The user hears it either way.
@MainActor
public protocol AppletOutcomeRoute: AnyObject {
  func deliver(_ notice: AppletNotice)
}

/// The pane side of the applet contract. The host knows which pane an applet runs in, so it fills in
/// the message source.
@MainActor
public protocol AppletHost: AnyObject {
  /// Delivers `text` the way `delivery` says, and admits a new history record for it. Returns the
  /// record's ID. The protocol has no default for it, so a host cannot drop a delivery unnoticed.
  @discardableResult
  func applet(
    _ applet: any Applet, send delivery: StatusDelivery, level: StatusLevel, text: String
  ) -> StatusRecordID?

  /// A route for the outcome of work the user started, such as a save, that may end after the
  /// pane's window closed. The applet takes it when the work begins and holds it until the outcome
  /// is delivered. The window takes its hosts with it when it closes, so a host the applet asks at
  /// the end may already be gone. Nil when the host has no such route.
  ///
  /// The protocol has no default for it, so a host cannot drop a late outcome by omission.
  func outcomeRoute() -> (any AppletOutcomeRoute)?

  /// The applet has nothing left to run, so its pane should close.
  func appletDidExit(_ applet: any Applet)

  /// The title or the segments changed.
  func appletDidChange(_ applet: any Applet)

  /// The applet's tab list changed. `change` says what: the tabs that opened, closed, or changed
  /// their title, details, or markers, and whether the selection moved. It fires for tabs in the
  /// background too, which `appletDidChange` does not report. The call has no form without a
  /// change, so a report that forgets to say what changed does not compile. An applet reports a
  /// change that names no tab and no selection move as nothing.
  func appletTabsDidChange(_ applet: any Applet, change: AppletTabChange)

  /// Asks the user. Nothing happens until the user answers. The question ends as a cancel when the
  /// lifetime does, so an answer never reaches an asker that moved on. A question that carries a
  /// lifetime also waits its turn behind the window's other such questions, and never shows when
  /// its lifetime ended while it waited. Without a lifetime the question shows at once.
  func applet(_ applet: any Applet, confirm request: AppletConfirmation, lifetime: LinkLifetime?)
    async -> Bool

  /// Asks the user Save, Don't Save, or Cancel for unsaved work a close of some tabs would lose.
  /// The question ends as a cancel when the lifetime does, and it waits its turn behind the
  /// window's other questions that carry a lifetime. A host that cannot ask answers cancel, so a
  /// close it cannot ask about never loses work.
  ///
  /// The protocol has no default for it, nor for the two calls below, so a host that forwards to
  /// another cannot drop one by omission.
  func applet(
    _ applet: any Applet, askUnsaved question: AppletUnsavedQuestion, lifetime: LinkLifetime
  ) async -> AppletUnsavedAnswer

  /// Shows the wait for saves under way, with Cancel and a button that stops them, and returns once
  /// the wait is over or the user chose. The host shows nothing while a save of the pane asks a
  /// question of its own. The wait ends as a cancel when the lifetime does. It does not stop
  /// anything itself.
  func applet(_ applet: any Applet, awaitSaves wait: AppletSaveWait, lifetime: LinkLifetime) async
    -> AppletSaveWaitAnswer

  /// A save is about to show a question or a panel of its own, or that one has ended. The calls
  /// come in pairs.
  func applet(_ applet: any Applet, savePrompting: Bool)

  /// Asks the user for a permission. Nothing happens until the user answers. A host that cannot
  /// ask answers deny. The question ends as a deny when the lifetime does. Every question that
  /// shares a scope must share a lifetime, since the host ends them together.
  func applet(
    _ applet: any Applet, askPermission request: AppletPermissionRequest, lifetime: LinkLifetime?
  ) async -> AppletPermissionAnswer

  /// Makes a move that takes something from the user for a program, under the budget of its kind.
  /// The host checks the source's budget, runs `move`, and spends a turn only when `move` returns
  /// true, in one turn of the main actor. A source with no turns left is refused with
  /// `rate-limited`, and `move` never runs. A nil source is not a program's command, so the host fails it
  /// as an internal error and `move` never runs.
  /// The protocol has no default, so an applet cannot reach the keyboard unbudgeted by omission.
  func applet(
    _ applet: any Applet, take kind: ProgramBudgetKind, for source: ProgramBudgetSource?,
    move: () -> Bool
  ) throws(AppletCommandError) -> Bool

  /// How long until a source may take a turn of the kind: nil when it may now, and the seconds
  /// until one comes back otherwise. A source of nil is not a program's command and never has one,
  /// so it reads as an infinite wait. The call reads the budget, and posts and spends nothing.
  func applet(
    _ applet: any Applet, secondsUntilTurn kind: ProgramBudgetKind, for source: ProgramBudgetSource?
  ) -> TimeInterval?

  /// Tells the user, once for the stretch, that a program ran out of turns of the kind, for a
  /// refusal the applet itself carried out without asking the gate. It spends nothing, and it
  /// posts nothing when the source has no entry or its line was already posted.
  func applet(
    _ applet: any Applet, noteRefusal kind: ProgramBudgetKind, for source: ProgramBudgetSource?)

  /// The next close stamp of the window. Stamps only grow, and pane closes draw from the same
  /// counter, so the window can order a closed tab against a closed pane. An applet asks for one
  /// when it records a close, after any question has been answered.
  func issueCloseStamp() -> UInt64

  /// Reports that a terminal or REPL session started in the given tab. The PID and start time
  /// identify the spawned process. The session generation identifies this session instance within
  /// the tab. The host records this as a session root for authority checking.
  func applet(
    _ applet: any Applet, sessionStarted tab: AppletTabID, pid: pid_t, started: Int,
    generation: UInt64)

  /// Reports that a session ended in the given tab. The host removes the session root.
  func applet(_ applet: any Applet, sessionEnded tab: AppletTabID, pid: pid_t, started: Int)

  /// The user asked to open a file the pane lists. The host walks outward from this pane to the
  /// nearest pane that opens the file, as it does for the user's File > Open, and opens it in a new
  /// pane beside this one when none does.
  func applet(_ applet: any Applet, open file: URL)

  /// The user clicked a path the pane showed as text. The host checks through a lookup helper that the
  /// path is still the file or folder it names, with no link on the way, and opens what that check
  /// opened. It then walks as `open` does.
  ///
  /// The call returns once the open is settled or given up, which includes a wait the user can
  /// cancel.
  func applet(_ applet: any Applet, openShown shown: ShownPath) async

  /// The user dropped files on the pane, outside anything in it that takes a drop itself. The host
  /// opens them as one batch from this pane, as it does a drop on the Dock icon, so each walks to
  /// the nearest pane that opens it and a large batch asks first.
  func applet(_ applet: any Applet, openFiles files: [URL])

  /// The pane has a web or mail link to open, and it already checked that its own rules let the
  /// link open. The host walks outward from this pane to the nearest pane that can open it. For the
  /// user it hands the link to the system when none can and the user agrees. A program's open never
  /// does. The answer arrives once the open is settled, which can include a question the user
  /// answers. The request's lifetime ends the question when the pane's reason for asking is gone.
  func applet(_ applet: any Applet, openLink request: LinkRequest) async -> LinkOpenOutcome

  /// The menu for one of the applet's tabs, built now from the host's state and the applet's
  /// published tabs. Nil when the host has nothing to offer. The applet's tab bar asks as the user
  /// opens the menu, so the call never waits on an applet or a script.
  func applet(_ applet: any Applet, menuForTab tab: AppletTabID) -> NSMenu?

  /// The pane has a notice for its banner, or the notice is over. A notice replaces the one the
  /// pane showed. Nil clears it. The status bar's warning is posted apart from this call and stays
  /// as the record.
  func applet(_ applet: any Applet, loadFailure notice: LoadFailureNotice?)

  /// Takes over the files the user dropped or picked for this pane, which adds a tab for each. The
  /// host has each one checked and opened away from uniterm's threads, shows the wait with a way to
  /// cancel it, and then adds the tab. The task returns once every file has its tab or was given up.
  /// Nil when the host does not take them over, and the applet then adds the tabs itself.
  func applet(_ applet: any Applet, openInPane files: [URL]) -> Task<Void, Never>?
}

extension AppletHost {
  /// A host with no lookup helpers leaves the adds to the applet.
  public func applet(_ applet: any Applet, openInPane files: [URL]) -> Task<Void, Never>? { nil }

  /// Asks a question that nothing can end but the user's answer.
  public func applet(_ applet: any Applet, confirm request: AppletConfirmation) async -> Bool {
    await self.applet(applet, confirm: request, lifetime: nil)
  }

  /// A turn on the status bar, an entry in the history, and the unseen signal of the level.
  public func applet(_ applet: any Applet, post level: StatusLevel, text: String) {
    self.applet(applet, send: .message, level: level, text: text)
  }

  /// A host that has no way to open files says so, so a click never fails silently.
  public func applet(_ applet: any Applet, open file: URL) {
    self.applet(applet, post: .warning, text: "uniterm cannot open files from this pane.")
  }

  /// A host that has no way to open files says so, so a click never fails silently.
  public func applet(_ applet: any Applet, openShown shown: ShownPath) async {
    self.applet(applet, post: .warning, text: "uniterm cannot open files from this pane.")
  }

  /// A host that has no way to open files says so, so a drop never fails silently.
  public func applet(_ applet: any Applet, openFiles files: [URL]) {
    self.applet(applet, post: .warning, text: "uniterm cannot open files from this pane.")
  }

  /// A host that has no way to open links says so, so a click never fails silently.
  public func applet(_ applet: any Applet, openLink request: LinkRequest) async -> LinkOpenOutcome {
    self.applet(applet, post: .warning, text: "uniterm cannot open links from this pane.")

    return .refused
  }

  /// A host with no banner shows nothing. The warning on the status bar still tells the user.
  public func applet(_ applet: any Applet, loadFailure notice: LoadFailureNotice?) {}

  /// A host with no tab actions offers no menu.
  public func applet(_ applet: any Applet, menuForTab tab: AppletTabID) -> NSMenu? { nil }

  /// A host that has no way to ask denies, so a permission is never granted by omission.
  public func applet(
    _ applet: any Applet, askPermission request: AppletPermissionRequest, lifetime: LinkLifetime?
  ) async -> AppletPermissionAnswer { .deny }

  /// Asks a permission that nothing can end but the user's answer.
  public func applet(_ applet: any Applet, askPermission request: AppletPermissionRequest) async
    -> AppletPermissionAnswer
  {
    await self.applet(applet, askPermission: request, lifetime: nil)
  }
}

/// What built an applet that is about to start.
public enum StartOrigin: Sendable, Equatable {
  /// The window rebuilt the applet from the saved layout of an earlier launch.
  case restore

  /// Anything else: a new pane, a pane reopened by undo, or a launcher swap.
  case user

  /// The origin of the first load the applet begins.
  public var loadOrigin: LoadOrigin {
    switch self {
    case .restore: return .restore
    case .user: return .user
    }
  }
}

/// How an applet answers a request to reopen one of its closed tabs.
public enum TabReopenResult: Sendable, Equatable {
  /// The tab is back. The title names it for the window's message.
  case reopened(title: String)

  /// The applet holds no closed tab with this stamp.
  case missing

  /// The tab could not come back, and the applet is unchanged. The entry stays for another try.
  /// The reason is what the window shows after the tab's name. It says why, and what to do next
  /// when the applet knows. The window adds a full stop when the reason has none.
  case failed(title: String, reason: String)
}

/// The folder a reopened tab starts in, as the window found it.
public enum ReopenFolder: Sendable, Equatable {
  /// The tab starts in no directory.
  case none

  case resolved(ResolvedDirectory)

  /// The folder at `path` could not be checked, for `reason`. The tab comes back waiting on
  /// `hint`, and says why.
  case unchecked(DirectoryHint, path: String, reason: String)
}

/// What an applet says when the window starts to reopen one of its closed tabs. The window then
/// resolves the directory off the main thread, and finishes the reopen or ends it.
public enum TabReopenStart: Sendable, Equatable {
  /// The applet holds no closed tab with this stamp.
  case missing

  /// The tab starts in no directory, so the window finishes the reopen at once.
  case noDirectory(title: String)

  /// The tab starts in the directory the hint resolves to. The entry is held until the window
  /// finishes the reopen or ends it.
  case directory(title: String, hint: DirectoryHint)
}

/// How an applet answers a request to close its current tab.
public enum TabCloseResult: Sendable, Equatable {
  /// The tab closed.
  case closed

  /// The user was asked and said no, or the tab to close is gone.
  case declined

  /// The applet already has a question up, so it asked nothing and closed nothing. The applet tells
  /// the user so, with `AppletTabClosing.questionPendingNotice`.
  case questionPending

  /// The applet has no tab to close. Closing the last tab is a pane close, which the host owns.
  case nothingToClose
}

/// What a pane runs. Every applet implements this contract.
///
/// The host sends the lifecycle events: `start`, `willQuit`, and `close`. It sends each when it
/// happens and does nothing else on the applet's behalf. It never keeps an applet alive after
/// closing it, and it never stops or signals the applet's work itself. The one exception is
/// `stopSavesUnderWay`, which relays a choice the user made by name. Hiding a view is not an
/// event, so an applet in a hidden window or a hidden pane keeps running. Each applet decides what
/// an event means for its own content.
///
/// Undo reopens a closed pane from its description, in the same place, with the same kind of
/// applet. An applet that wants an undo to bring back more saves it in the description's undo-only
/// part, which a layout file never holds.
@MainActor
public protocol Applet: AnyObject {
  var typeID: String { get }

  /// The view the pane hosts. It stays the same for the applet's life.
  var view: NSView { get }

  var title: String { get }
  var segments: [AppletSegment] { get }

  /// The tabs the palette finds. It is never empty. An applet with nothing to switch between
  /// publishes one tab for its whole session. The applet tells the host what changed, with
  /// `appletTabsDidChange`.
  var publishedTabs: AppletTabList { get }

  /// True when closing the applet would kill work that undo cannot bring back.
  var isRunningSomething: Bool { get }

  /// What a confirmation dialog calls the parts of the applet that are running something. An
  /// applet with tabs names each such tab, by title or by command. An applet that is not running
  /// anything names nothing.
  var runningLabels: [String] { get }

  /// Work a close would lose that saving keeps, such as pin edits not yet written to their file.
  /// One entry for each tab that holds some, in tab order, and none when there is none. Closing
  /// the pane, its window, or the app asks Save, Don't Save, or Cancel first, and lists every
  /// entry.
  var unsavedWork: [AppletUnsavedWork] { get }

  /// Saves the listed entries, which are entries of `unsavedWork` that a question named, and no
  /// other tab. It goes in the list's order, and it may ask the user where, so it can take a while.
  ///
  /// True when every listed save succeeded, even when a later edit leaves its tab unsaved again.
  /// False when the user cancelled or a save failed, which the applet reports itself, or when a
  /// save was stopped. The work saved before that stays saved. A stopped entry does not keep the
  /// later ones from being saved. A cancelled task saves no further entry.
  func saveUnsavedWork(_ listed: [AppletUnsavedWork]) async -> Bool

  /// The saves running now, one entry for each tab, in tab order. A tab can be saving and hold no
  /// unsaved work, as after an undo. A close and a quit wait for them before they ask anything.
  ///
  /// The applet tells the host with `appletDidChange` when a save starts or ends.
  var savesUnderWay: [AppletUnsavedWork] { get }

  /// Returns once no save is under way. It returns at once when none is.
  func untilSavesEnd() async

  /// Stops every save these tabs have under way before it replaces its file. The host calls it only
  /// when the user picks Stop Saving at a wait that named those tabs' files. It is no way to end an
  /// applet's work.
  ///
  /// It returns at once and never waits on a writing thread, since a write parked on a mount that
  /// does not answer may never return. Each save it stops has ended for its tab when this returns.
  /// A write that had not yet replaced its file then does not. One that had already begun to may
  /// still land, and the applet says so when it does. A stopped save reports no failure.
  func stopSavesUnderWay(of tabs: Set<AppletTabID>)

  /// Tells the applet that a close or a quit is settling its unsaved work, or has stopped. The user
  /// is being asked what to do with unsaved work, or the saves the user chose are running.
  ///
  /// Meanwhile the applet refuses a program's edit to any of its tabs, one opened meanwhile
  /// included, with words that say to try again. That bounds the question. An edit made after the
  /// question was asked is asked about again, so a program that kept editing would bring the
  /// question back for as long as it went on. The user's own edits are not refused, and are asked
  /// about again.
  ///
  /// Each true is followed by one false, however the settlement ends. Two settlements can cover
  /// one applet, so an applet counts them.
  func setSettlingUnsavedWork(_ settling: Bool)

  var host: (any AppletHost)? { get set }

  /// The directory the applet's current work is in, as an absolute path, as the applet holds it. A
  /// new pane opened from this one starts there once the caller has checked it. An applet with no
  /// such concept returns nil and says nothing.
  ///
  /// The property does no file-system work, because it runs on the main thread. The path may be
  /// gone, unreachable, or from another machine whose shell reported `localhost`. A caller that
  /// uses it as a place resolves it off the main thread first. Only a string test, such as that the
  /// path is absolute, belongs here.
  var currentDirectory: String? { get }

  /// The directory one tab's work is in, as `currentDirectory` is for the selected tab. The host
  /// asks before it tells a program the tab's title, since a title can name the folder. An applet
  /// whose tabs can sit in different folders answers for each. The default answers the pane's
  /// directory for every tab.
  func currentDirectory(of tab: AppletTabID) -> String?

  /// The applet is in a pane and on screen. It begins its work.
  ///
  /// The origin says what built the applet. `restore` means the window rebuilt it from the saved
  /// layout of an earlier launch, so the loads it begins are a restore and its notices say so. A
  /// pane reopened by undo, a launcher swap, and a new pane pass `user`. The origin has no default.
  /// An applet with no loads ignores it.
  func start(origin: StartOrigin)

  /// The host is done with the applet, and it is unusable afterwards. What the applet does next is
  /// its own choice. It may end its work at once, finish it after a delay, or save more state into
  /// its description. Work it keeps alive after close must be bounded in time and visible to the
  /// user.
  func close()

  /// The pane is about to close, before the host fails the replies that wait on it. An applet that
  /// holds a wait for a program ends it here with its own error, so the program learns why. `close`
  /// follows. An applet that holds no such wait ignores it.
  func paneWillClose()

  /// The app is quitting, and the layout is saved as soon as this returns. The applet puts into
  /// its description what is too costly to keep there all the time. The host sends it only when
  /// this instance saves the layout. An applet with nothing of that kind does nothing.
  func willQuit()

  /// Selects the tab with this ID. Returns false when the applet has no such tab, as when it
  /// closed. An applet with one tab selects nothing and returns true when the ID is that tab's.
  func selectTab(id: AppletTabID) -> Bool

  /// Gives the applet keyboard focus.
  func focus()

  /// Closes the applet's current tab, after asking when it is running something. The answer says
  /// whether it closed, the user declined, or the applet has no tab to close. Only the last lets
  /// the host close the pane. An applet without tabs always answers that it has none.
  func closeCurrentTab() async -> TabCloseResult

  /// Closes the tabs with these IDs, whether or not they are selected. It asks one question for the
  /// whole set when any of them would ask on its own close, and a declined question closes none of
  /// them. IDs the applet no longer has are skipped. The answer is `nothingToClose` when the set
  /// holds every tab the applet has, since closing the last tab is a pane close, which the host
  /// owns. An applet without tabs always answers that.
  ///
  /// The selection after a close follows the close button: a selected tab that closes hands it to
  /// the nearest tab that stays, preferring the one after it.
  func closeTabs(ids: [AppletTabID]) async -> TabCloseResult

  /// The stamps of the closed tabs the applet can reopen, newest first. The applet keeps the list.
  /// The host keeps no copy. An applet without tabs reports none.
  var closedTabStamps: [UInt64] { get }

  /// Starts to reopen the closed tab with this stamp. The window resolves the directory the tab
  /// starts in off the main thread, then calls `reopenTab` or `endReopen`.
  ///
  /// The entry is held until then. It leaves `closedTabStamps`, so a second request starts
  /// nothing. The applet still saves it with its layout, and its depth trim never evicts it.
  func beginReopen(stamp: UInt64) -> TabReopenStart

  /// Finishes a reopen that `beginReopen` started, in the folder the window found. The session
  /// starts at once with no second check, and a folder that could not be checked leaves the tab
  /// waiting. The tab goes back to its former place, and it is
  /// selected only when `select` is true. A failure keeps the entry in its stamp order, adds no
  /// tab, and leaves the selection as it was. The hold ends either way.
  func reopenTab(stamp: UInt64, startingIn folder: ReopenFolder, select: Bool)
    -> TabReopenResult

  /// Ends a reopen that `beginReopen` started and the window will not finish, because its pane or
  /// window went away or its actions are off. The entry returns to `closedTabStamps` in its
  /// stamp order.
  func endReopen(stamp: UInt64)

  func describe() -> AppletDescription

  /// The description as a layout file holds it: `describe()` without its undo-only part. The
  /// window's save calls it, and so does its change check for an applet with no
  /// `savedStateRevision`. The default builds `describe()` and drops the undo part. An applet
  /// whose undo part costs work overrides it and builds none.
  ///
  /// This is a protocol requirement, not only an extension member. A call through `any Applet`
  /// then reaches an applet's own answer instead of the default.
  func savedDescription() -> AppletDescription

  /// A counter of the applet's saved changes, or nil for an applet that keeps none.
  ///
  /// An applet that adopts it moves it before every `appletDidChange` report of a change to its
  /// saved description.
  ///
  /// The window records the value at each save and treats any other value at a later report as a
  /// layout change. It compares for inequality, so the step size means nothing.
  ///
  /// A move with no saved change is allowed and costs one save. Reading the value, and describing
  /// the applet, never move it. An applet never switches between nil and a value.
  ///
  /// A report that arrives before the move is a lost save. The window sees no difference, and the
  /// layout file keeps the old state until another change or quit.
  ///
  /// An applet with no revision keeps the older behavior. The window compares `savedDescription()`
  /// with the last saved one.
  var savedStateRevision: UInt64? { get }

  /// Tells the applet the palette to draw its own chrome with. The host calls it when the applet
  /// is installed and whenever the palette changes.
  func apply(_ palette: ThemePalette)

  /// Tells the applet its pane's control state. The host calls it as the applet takes a pane,
  /// before it starts, and on every change. A change that makes the pane controlled arrives before
  /// any program can address the pane, so the applet tightens its own policies first. An applet
  /// with no policy that depends on control ignores it.
  func controlDidChange(_ control: PaneControl)

  /// The grant ended: the controller was revoked, its run ended, or it disconnected. The applet
  /// drops everything it kept for the caller, such as a listing the caller read by handle. An
  /// applet that keeps nothing for a caller ignores it.
  func grantDidEnd(_ caller: AppletCaller)

  /// The user revoked the run whose driver drives this pane, and `caller` is that run's grant on
  /// its own pane. The run goes on, and the pane stays its own, so the grant has not ended. An
  /// applet that keeps work for a run it should drop on a revoke, such as a canvas's staged changes,
  /// drops it here. Nothing by default.
  func driverWasRevoked(_ caller: AppletCaller)

  /// A trust change ended what the run whose driver drives this pane read through `caller`, its
  /// grant on its own pane. The run goes on. The applet drops what it kept for the caller's reads.
  /// By default that is everything it kept for the caller, as `grantDidEnd(_:)` drops it. An applet
  /// that keeps run state apart from reads, such as a canvas's owner, overrides it.
  func driverReadsDidEnd(_ caller: AppletCaller)

  /// The host draws its control badge over the applet's top right corner, and this is how far in
  /// from the applet's trailing edge the badge reaches, gap included. Zero when no badge shows. An
  /// applet with a bar along its top edge keeps its trailing controls clear of that width.
  func hostBadgeReachDidChange(_ width: CGFloat)

  /// Tells the applet which grants can act on its pane now. The host calls it as the applet takes
  /// a pane, and on every control change, before the applet's tabs next publish. An applet that
  /// marks its tabs publishes the markers in `publishedTabs` and tells the host with
  /// `appletTabsDidChange`, as a change to every tab.
  func authorityDidChange(_ authority: PaneAuthority)

  /// Gives the applet the accounting its window keeps for the results programs hold. An applet that
  /// keeps results under handles counts them in it, so a grant's run cap and a tab's handle cap hold
  /// across the applet and the window's own captures. The host calls it as the applet takes a pane,
  /// before any program can address it.
  func shareResults(_ budget: ResultBudget)

  /// Performs a marker's action on one of the applet's tabs. Returns false when the applet has no
  /// such tab, or the tab's marker does not offer the action now.
  func performMarkerAction(
    _ action: AppletMarkerAction, kind: AppletMarkerKind, on tab: AppletTabID
  )
    -> Bool

  /// What the applet publishes about itself for the Pane Inspector, at pane level. Nothing by
  /// default.
  ///
  /// The read is synchronous and does not throw. It reads only what the applet already holds in
  /// memory. It does no file-system, process, network, or web view work, and it changes no state, so
  /// it sends no event and starts nothing. See `AppletInspectionSection` for what to publish.
  func inspectionSections() -> [AppletInspectionSection]

  /// What the applet publishes about one of its tabs. The host asks only for IDs it read from
  /// `publishedTabs` in the same turn. An ID the applet does not hold answers nothing, and never
  /// traps. The same rules as `inspectionSections()` hold.
  func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection]
}

extension Applet {
  public func savedDescription() -> AppletDescription { describe().withoutUndoState }

  public var savedStateRevision: UInt64? { nil }

  public func willQuit() {}

  public func paneWillClose() {}

  public func controlDidChange(_ control: PaneControl) {}

  public func grantDidEnd(_ caller: AppletCaller) {}

  public func driverWasRevoked(_ caller: AppletCaller) {}

  public func driverReadsDidEnd(_ caller: AppletCaller) { grantDidEnd(caller) }

  public func hostBadgeReachDidChange(_ width: CGFloat) {}

  public func authorityDidChange(_ authority: PaneAuthority) {}

  public func shareResults(_ budget: ResultBudget) {}

  public func performMarkerAction(
    _ action: AppletMarkerAction, kind: AppletMarkerKind, on tab: AppletTabID
  ) -> Bool { false }

  public func inspectionSections() -> [AppletInspectionSection] { [] }

  public func inspectionSections(of tab: AppletTabID) -> [AppletInspectionSection] { [] }

  public func closeCurrentTab() async -> TabCloseResult { .nothingToClose }

  public func closeTabs(ids: [AppletTabID]) async -> TabCloseResult { .nothingToClose }

  public var closedTabStamps: [UInt64] { [] }

  public func beginReopen(stamp: UInt64) -> TabReopenStart { .missing }

  public func reopenTab(stamp: UInt64, startingIn folder: ReopenFolder, select: Bool)
    -> TabReopenResult
  { .missing }

  public func endReopen(stamp: UInt64) {}

  public func apply(_ palette: ThemePalette) {}

  public func selectTab(id: AppletTabID) -> Bool {
    publishedTabs.contains(id)
  }

  public var currentDirectory: String? { nil }

  public func currentDirectory(of tab: AppletTabID) -> String? { currentDirectory }

  public var unsavedWork: [AppletUnsavedWork] { [] }

  public func saveUnsavedWork(_ listed: [AppletUnsavedWork]) async -> Bool { true }

  public var savesUnderWay: [AppletUnsavedWork] { [] }

  public func untilSavesEnd() async {}

  public func stopSavesUnderWay(of tabs: Set<AppletTabID>) {}

  public func setSettlingUnsavedWork(_ settling: Bool) {}

  /// An applet with one part running names itself by its title.
  public var runningLabels: [String] {
    isRunningSomething ? [title] : []
  }
}

/// Unsaved work one tab of an applet holds, as a close dialog names it.
public struct AppletUnsavedWork: Sendable, Equatable {
  /// What the dialog lists, such as the file's name. It is shown as is, so it carries no
  /// program-supplied text.
  public let label: String

  /// The tab that holds the work.
  public let tab: AppletTabID

  /// Moves with each edit of the tab, so an entry taken before an edit differs from one taken
  /// after it. A host that let an entry go asks again about the edit.
  public let edit: Int

  public init(label: String, tab: AppletTabID, edit: Int = 0) {
    self.label = label
    self.tab = tab
    self.edit = edit
  }
}

/// A wait for saves under way, which the host shows with Cancel and a button that stops them.
public struct AppletSaveWait {
  /// The files being saved.
  public var labels: [String]

  /// What the two choices do.
  public var detail: String

  /// The button that stops the saves, such as "Close and Stop Saving".
  public var stopTitle: String

  /// True once what the wait is for has ended.
  public var isOver: @MainActor () -> Bool

  /// Returns when `isOver` or `isStale` may have turned true.
  public var untilOver: @MainActor () async -> Void

  /// True once the wait names other files than the ones being saved, or its `detail` has stopped
  /// being true. The host takes the wait down, and its asker makes a new one.
  public var isStale: @MainActor () -> Bool = { false }

  /// True when this takes the place of a wait the user was already shown, so it shows at once.
  public var replacesShownWait = false

  public init(
    labels: [String], detail: String, stopTitle: String,
    isOver: @escaping @MainActor () -> Bool, untilOver: @escaping @MainActor () async -> Void
  ) {
    self.labels = labels
    self.detail = detail
    self.stopTitle = stopTitle
    self.isOver = isOver
    self.untilOver = untilOver
  }

  /// The title of the wait's dialog.
  public var title: String {
    labels.count == 1
      ? "Waiting for \u{201C}\(labels[0])\u{201D} to save"
      : "Waiting for \(labels.count) files to save"
  }
}

/// How a wait for saves under way ended.
public enum AppletSaveWaitAnswer: Sendable, Equatable {
  /// The saves ended, so the close goes on.
  case ended

  /// The wait went stale before the user chose. `shown` is true when the user had seen it.
  case changed(shown: Bool)

  /// The user chose to stop the saves. The caller stops them.
  case stop

  /// The user cancelled, or the wait's lifetime ended. The saves go on.
  case cancel
}

/// A question about unsaved work that a close of some tabs would lose. One question lists every tab
/// with such work that the close would end.
public struct AppletUnsavedQuestion: Sendable, Equatable {
  public var title: String
  public var detail: String

  /// One label for each tab with unsaved work.
  public var labels: [String]

  public init(title: String, detail: String, labels: [String]) {
    self.title = title
    self.detail = detail
    self.labels = labels
  }
}

/// How the user answered a question about unsaved work.
public enum AppletUnsavedAnswer: Sendable, Equatable {
  /// Save the work, then close.
  case save

  /// Close, and let the work go.
  case discard

  /// Keep everything as it is.
  case cancel
}
