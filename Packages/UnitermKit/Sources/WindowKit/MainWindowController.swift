import AppKit
import AppletKit
import ChildGuardWire
import ControllerTrust
import DirectoryResolution
import ExecDriver
import LayoutKit
import PaneModel
import PlaceSearch
import Preferences
import QuestionsApplet
import ScriptHost
import SourceAccess
import StatusKit
import Theme

/// Makes the applet that a new pane runs. The start is where the new pane starts. A held path is
/// one the pane it was opened from reported, and the applet checks it off the main thread before
/// it starts a shell there. A resolved one was checked already. It is nil for the first pane of a
/// window, and the factory picks the start then. The factory throws when it cannot start the
/// choice. The window controller owns what it returns.
public typealias AppletFactory = @MainActor (AppletChoice, StartDirectory?) throws -> any Applet

/// Hosts one window with a full-size content view. Content extends under the title bar, and the
/// standard traffic lights stay. The content area holds a tree of panes, and each pane runs one
/// applet.
@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate {
  /// The window's message queue. Anything in the window may post to it.
  public let statusCenter: StatusCenter

  let contentController: MainContentViewController
  let paneArea: PaneAreaView
  private let appearance: AppearanceController
  private let placement: StatusBarPlacement
  private let palettePlacement: PalettePlacement
  private let makeApplet: AppletFactory
  private let places: PlaceServices
  private let restorers: AppletRestorers
  private var appearanceToken: UUID?
  private var statusToken: UUID?
  private var started = Set<ObjectIdentifier>()

  /// The applets the launch restore built. Each starts once with the restore origin. Everything
  /// else starts with the user origin.
  private var launchRestored = Set<ObjectIdentifier>()
  private(set) var panesClosed = false

  /// The files that wait to open in this window, which its banner shows.
  let openWaits = OpenWaits()
  private(set) var historyVisible = false

  /// The ID scripts name this window by. The set that opened the window assigns it.
  public internal(set) var scriptWindowID: UInt64 = 0

  /// The identities programs name places by. The set that opened the window shares its own, so an
  /// identity names the same place in every window.
  var placeIdentities = PlaceIdentities()

  private struct HostEntry {
    weak var applet: (any Applet)?
    let host: PaneStatusHost
  }

  /// Each applet's host, keyed by the applet. The applet holds its host weakly.
  private var hosts: [ObjectIdentifier: HostEntry] = [:]

  /// The commands the window runs. One registry serves every window of the app.
  let commands: CommandRegistry

  /// The applet types the app ships. The palette names each tab's applet from them. A pane whose
  /// type has no declaration, such as the launcher, shows its tabs as plain tabs.
  let appletTypes: [AppletTypeDeclaration]

  /// The pane that had focus when the palette showed, nil while it is hidden. It is the pane that
  /// every command run from the palette targets. It is fixed when the palette shows, so a command
  /// never reads the focus that the palette itself holds.
  var paletteTarget: NodeID?

  var isPaletteVisible: Bool { paletteTarget != nil }

  /// The applet type of the pane the palette opened from, recorded as it opened. A command of this
  /// type runs in that pane. It outlives the pane, so a closed origin keeps its own type's rows
  /// from counting as foreign.
  var paletteTargetTypeID: String?

  /// The origin pane's name from the layout, such as "Browser 1 of 2", read while the pane lives.
  /// The gone-pane message names the pane by it.
  var paletteTargetName: String?

  /// The pane that wears the walk's outline now, while a foreign command's row is selected.
  var paletteOutlined: NodeID?

  /// True when keyboard focus was in the content of the target pane as the palette opened, and not
  /// in a field such as the find bar. A controller's commands list only then, since a find field
  /// or a sheet keeps what its user types. The palette moves focus out of the pane as it opens, so
  /// the fact is read before that and fixed until the palette hides.
  var paletteOpenedFromContent = false

  /// The pane whose badge shows now that the controller's keys are live in it. Only the pane whose
  /// opted-in content holds the keyboard has them.
  var keysLivePane: NodeID?

  /// The key event the window decided at its key-equivalent point, so its send point never decides
  /// it again.
  var decidedKeyEvent: NSEvent?

  /// The access mode of each pane. The window holds it, never an applet.
  var paneControls = PaneControlTable()

  /// Which connections act for which pane, and their names. The set of windows gives it to each
  /// window. Without one, no connection acts for any pane.
  weak var controllerAuthority: (any ControllerAuthority)?

  /// The remembered approvals of verified driver packages. Without it, no driver keeps one.
  weak var driverTrust: DriverTrust? {
    didSet { observeDriverTrust() }
  }

  var driverTrustToken: ChangeObservers.Token?

  /// The interpreter the user bound to each script driver package. Without it, a pick applies to
  /// one run.
  weak var interpreterBindings: InterpreterBindings?

  /// The set of windows this one belongs to. A go-to reaches the other windows through it, and
  /// numbers them in the Window menu's order. A window outside a set sees only itself.
  weak var windowSet: WindowSet?

  /// Brings another window forward for a go-to. The set gives it the real one, and a test replaces
  /// it to see when the raise happens.
  var raiseWindow: (MainWindowController) -> Void = { _ in }

  /// Each pane's exec driver declaration and where it stands, keyed by pane.
  var execAttachments: [NodeID: ExecAttachment] = [:]

  /// The pane each open form was asked from, keyed by the requester. A pane in it shows the asking
  /// badge until the requester's form resolves.
  var askers: [String: NodeID] = [:]

  /// The last owner ID this window gave a driver run itself, when it has no window set to issue them.
  var lastDriverOwner: UInt64 = 0

  /// Issues the number of a driver run's owner. The window set gives every window one counter, so
  /// no two drivers app-wide share a number, and the grant named after it is unique app-wide. The
  /// result store's budget sums by grant, so a number two windows both used would make two programs
  /// spend one cap. A window with no set counts alone.
  var issueDriverOwner: (@MainActor () -> UInt64)?

  func nextDriverOwner() -> UInt64 {
    if let issue = issueDriverOwner { return issue() }

    lastDriverOwner += 1

    return lastDriverOwner
  }

  /// The owners whose layout is being prepared now. Each owner has at most one, so a controller
  /// that sends layouts faster than they finish cannot hold more than one layout's applets.
  var layoutsInPreparation = Set<GroupOwner>()

  /// Checks every directory a layout, a reopened tab, and a new pane names, off the main thread.
  /// The app has one. Tests replace it.
  var directories: DirectoryResolver

  /// What opens one path a driver's command names, inside the driver's read scope. Tests replace it
  /// with one that blocks.
  var scopedOpener: WindowScripting.ScopedOpener = WindowSet.noScopedOpener

  /// Where the folders of a driver's read scope and launch lead.
  var folderResolver: FolderResolving = WindowSet.noFolderResolver

  /// Where they lead, and which parts of their paths are links.
  var linkResolver: FolderResolving = WindowSet.noFolderResolver

  /// The most path walks one driver run may have running at once.
  var maxDriverWalks = WindowScripting.defaultMaxWalksPerCaller

  /// The one dispatch every applet command in this window goes through, from a remote caller or
  /// an exec driver. Tests replace it with one they step by hand.
  var dispatcher = ControlDispatcher()

  /// What a grant's results are counted in. The window set gives every window the same budget, so a
  /// grant's run cap and a tab's handle cap hold across the grant's windows, the window's own
  /// captures, and its panes' stores.
  private(set) var resultBudget = ResultBudget()

  /// Counts this window's results in the app's budget, from its capture store to each applet it
  /// hosts. The window set calls it as it takes the window, before any pane can hold a result.
  func useResultBudget(_ budget: ResultBudget) {
    guard budget !== resultBudget else { return }

    resultBudget = budget
    programCaptures.store.share(budget)

    for entry in hosts.values { entry.applet?.shareResults(budget) }
  }

  /// The PNGs of the captures programs took in this window, each kept under a handle until it is
  /// discarded, its grant ends, or its pane closes.
  lazy var programCaptures = ProgramCaptureHandles(budget: resultBudget)

  /// The panes and grants a capture-failure notice was posted for. A grant posts at most one for a
  /// pane until it ends.
  var programCaptureNotices: Set<ProgramCaptureNoticeKey> = []

  /// Who may launch which driver. The window set gives every window the same one, so the
  /// Pending Requests panel lists them all.
  var launchAuthority = ExecLaunchAuthority()

  /// The runs that asked to adopt a restored group. The window set gives every window the same
  /// one, so the Pending Requests panel lists them all.
  var adoptionRequests = AdoptionRequests()

  /// The controller each group last belonged to, as the selector uniterm verified for it, and the
  /// record a restored group was read with. It is a hint for matching and display, and it grants
  /// nothing. A group with no entry has no record.
  var groupRecords = GroupRecordTable()

  /// The groups that came back from a saved layout and have had no owner since. Only these are
  /// offered to a run that asks to adopt.
  var restoredGroups = Set<NodeID>()

  /// The groups the window has already taken a record for, so only a new group is recorded.
  var knownGroups = Set<NodeID>()

  /// What a run that asked to adopt was told about a group it was not offered, for the badges.
  /// They clear when the run ends.
  var adoptionNotes: [UInt64: [AdoptionNote]] = [:]

  var revalidatingAdoptions = false

  /// The base a driver's environment starts from. Tests replace it.
  var execEnvironment = ExecEnvironment.current()

  /// The private folder that holds the verified copy of each driver package a pane runs. The
  /// window set gives every window the folder the controllers' snapshots use. Without one, a
  /// package driver cannot run.
  var driverRunsRoot: URL?

  /// How long a driver has after SIGTERM before SIGKILL.
  var execKillGrace: DispatchTimeInterval = .seconds(2)

  /// What ends a driver if the app dies. The window set gives every window the same one. Without
  /// one, drivers run unguarded.
  var childRegistrar: (any ChildRegistrar)?

  /// Asks the user for a driver's environment values. Tests replace it.
  var execValuesAsker: ExecValuesAsker = ExecValuesSheet.present

  /// The permission questions every window and the script host share. The window set gives every
  /// window the same one.
  var permissionRequests = PermissionRequests()

  /// The clipboard a driver's typed clipboard requests reach. Without one, they are refused.
  weak var clipboard: (any ScriptClipboard)?

  /// The route a click on a path in a pane goes through. The window set gives every window the
  /// same one. Without one, a click says so and opens nothing.
  weak var routedOpener: RoutedOpener?

  /// Counts permission questions with no scope, so each gets a key of its own.
  var lastPermissionScope: UInt64 = 0

  /// The tabs that took focus, newest first. It lives in memory only. A tab ID is never reused, so
  /// an entry for a tab that closed is harmless. A reported remove and a pane that leaves prune it,
  /// and the worker counts only the tabs it still holds.
  var tabRecency: [PaletteTabKey] = []

  static let maximumRecentTabs = 64

  /// How long a burst of tab changes waits before the palette updates its rows. Typing refreshes the
  /// list at once, so only changes from the applets are held back.
  static let paletteRefreshInterval: TimeInterval = 0.1

  /// True while a held-back refresh is waiting. A change that arrives meanwhile joins it.
  var paletteRefreshPending = false

  /// How long an unanswered ranking waits before the field shows that it is pending. A reply that
  /// comes sooner never shows it.
  static let palettePendingDelay: TimeInterval = 0.25

  /// Where the palette's worker runs. A test injects one that runs at once, or one it steps.
  let paletteExecutor: PaletteWorkExecutor

  /// Ranks the tabs and commands off the main thread, from an index of every tab of the window.
  let paletteWorker = PaletteRankWorker()

  /// The newest ranking asked for. A hidden palette bumps it too, so a late answer is dropped.
  var paletteGeneration = 0

  /// The ranking whose rows the view shows. Refreshes and pages answer to it.
  var paletteShownGeneration: Int?

  /// True when a change arrived while a ranking was in flight. The ranking's rows are then brought
  /// up to date once they land.
  var paletteChangedWhileRanking = false

  /// True while the wake that shows the pending state is armed.
  var paletteOverdueArmed = false

  /// The applet each pane's tabs were last read from, so a replaced applet reads as a swap.
  var paletteIngested: [NodeID: PaletteIngestedApplet] = [:]

  /// The pane order the worker last heard.
  var paletteSentOrder: [NodeID] = []

  /// The go-to links of the palette's target tab. Finding them can walk the tabs of other panes, so
  /// they are found when the palette shows and when an event changes them, and never per keystroke.
  var paletteGoToLinks: [(link: GoToLink, owner: GroupOwner)]?

  /// True when a report from the target pane may have changed the target tab's go-tos.
  var paletteGoToStale = false

  /// The markers the target tab carried when its go-tos were found. A retitle leaves them alone and
  /// cannot change a link, so only a report that brings other markers makes the links stale.
  var paletteGoToOriginMarkers: AppletMarkerSet?

  /// How many times the go-to links were found. A test reads it to show a keystroke or a retitle
  /// finds none.
  var paletteGoToBuilds = 0

  /// Starts a wake after a delay. Tests replace it with one they fire by hand.
  var paletteWake: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, action in
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(delay))
      action()
    }
  }

  /// Starts the wake that shows the pending state, apart from the refresh wake so a test fires each
  /// by hand without the other.
  var palettePendingWake: (TimeInterval, @escaping @MainActor () -> Void) -> Void = {
    delay, action in
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(delay))
      action()
    }
  }

  /// The window's closed panes, as descriptions. No closed applet is kept alive.
  private(set) var ledger: CloseUndoLedger

  /// The last stamp issued. One counter orders the closes of panes and of every applet's tabs. It
  /// counts closes and never reads the clock.
  private var lastCloseStamp: UInt64 = 0

  /// Asks the user before something is ended that undo cannot bring back. Tests replace it.
  var confirmer: CloseConfirmer = CloseDialog.present

  /// Asks before Give Group gives a list of tabs too long for its menu item. Tests replace it.
  var giveGroupConfirmer: GiveGroupConfirmer = GiveGroupSheet.present

  /// Asks a question that carries a lifetime, and ends it as a cancel when the lifetime ends.
  var endingConfirmer: HandoffConfirmer = CloseDialog.presentEnding

  /// Lets one such question at a time show. AppKit would queue a second sheet where its asker
  /// could not end it, so a second question waits here and never shows once its lifetime ended.
  private let lifetimeQuestions = HandoffQueue()

  /// Asks before a close would lose unsaved work. Tests replace it.
  var unsavedConfirmer: UnsavedConfirmer = UnsavedDialog.present
  var endingUnsavedConfirmer: UnsavedHandoffConfirmer = UnsavedDialog.presentEnding

  /// The question the window is asking now, if any. A second question is not stacked on it.
  private(set) var pendingGuard: Task<Void, Never>?

  /// Shows the wait for saves under way. Tests replace it.
  var saveWaitConfirmer: SaveWaitConfirmer = CloseDialog.presentSaveWait

  /// How long a save may run before the wait shows. Tests set it to zero, so none sleeps.
  var saveWaitDelay = Duration.milliseconds(300)

  /// Waits out `saveWaitDelay`. Tests replace it, so they end the delay themselves.
  var saveWaitSleep: @Sendable (Duration) async throws -> Void = {
    try await Task.sleep(for: $0)
  }

  /// Runs each time a wait holds back for a question or a sheet of the window. A test sets it to
  /// hear that the wait did not show.
  var onSaveWaitHeld: (() -> Void)?

  /// The questions and panels the window's saves have up, and the waits that step aside for them.
  var savePrompts = 0
  var saveWaitSheets: [(sheet: LinkLifetime, wait: AppletSaveWait)] = []
  var saveWaitSignals: [OneShotSignal] = []

  /// Ends when the window closes, so no close of its panes outlives it.
  private let closeLifetime = LinkLifetime()

  /// Applets that ended on their own and are still in the tree, such as a last pane left behind by
  /// a cancelled window question. Closing one asks nothing.
  private var exitedApplets = Set<ObjectIdentifier>()

  /// Runs once, when the window closes. The set of windows uses it to let go of the controller.
  var onClose: ((MainWindowController) -> Void)?

  /// Runs when the window becomes key. The set of windows uses it to remember which was key last.
  var onBecomeKey: ((MainWindowController) -> Void)?

  /// Runs when something the Pane Inspector shows may have changed: focus, a title or status
  /// segments, the tabs, or who controls a pane. The window set turns it into one app-level feed.
  /// A caller marks itself dirty and reads later, since this runs in the middle of the change.
  var onInspectableChange: (() -> Void)?

  /// What the last snapshot of the window recorded for one pane. An applet with a saved-state
  /// revision records the applet and the revision, and no description. Any other applet records
  /// its saved description. The applet is held weakly and compared by identity, so a replacement
  /// that reports the same revision still counts as a change.
  struct SavedMark {
    weak var applet: (any Applet)?
    let revision: UInt64?
    let description: AppletDescription?
  }

  /// The mark of each pane as of the last snapshot of the window.
  private var savedMarks: [NodeID: SavedMark] = [:]

  /// The focus the layout file named inside a stand-in's kept bytes, by stand-in pane.
  private var keptFocus: [NodeID: NodeID] = [:]

  /// Runs when something a saved layout holds changes: the pane tree, the focus, the window's frame,
  /// or an applet's description.
  var onLayoutChange: (() -> Void)?

  /// Runs when a controller of this window may have started, stopped, or ended being suspended.
  /// The window set shows the slot from every window's controllers.
  var onSuspensionChange: (() -> Void)?

  /// Runs when a terminal or REPL session starts in a pane. Reports to the session registry for
  /// authority checking.
  var onSessionStarted:
    (
      (UInt64, NodeID, AppletTabID, pid_t, Int, UInt64) -> Void
    )?

  /// Runs when a session ends.
  var onSessionEnded: ((UInt64, NodeID, AppletTabID, pid_t, Int) -> Void)?

  /// The tab each running session root belongs to. The scripting host knows a root only by its
  /// process, so the window keeps the tab beside it and joins the two for the controlling chip. An
  /// entry goes before the end of its session is reported, so the refresh that report causes never
  /// sees a tab whose session has ended. The pane is kept so that closing a pane drops any entry
  /// whose end the applet never reported.
  ///
  /// The generation is kept so a pane that moves to another window can report each session there
  /// again under the generation the session started with. The host tells a session's grants and
  /// forms apart by it.
  var sessionTabs: [ProcessIdentity: (pane: NodeID, tab: AppletTabID, generation: UInt64)] = [:]

  /// The visible area of the screen the window is on. A window never asks for more room than that.
  /// Tests replace it.
  var visibleFrameProvider: @MainActor (NSWindow) -> NSRect? = { window in
    (window.screen ?? NSScreen.main)?.visibleFrame
  }

  /// The settings store supplies the status bar position, which is global to every window. The
  /// identifier names the window to accessibility, so it must differ between open windows.
  ///
  /// The undo policy sets how many closes the window remembers.
  ///
  /// A restored window takes its pane tree and its applets from the saved layout, and `makeApplet`
  /// is not called for the first pane. A routed window holds `routed` as its only pane, starts no
  /// shell beside it, and takes no directory from anywhere. Otherwise the first pane starts in
  /// `directory`.
  ///
  /// A routed window with `movedPane` holds a pane that moved out of another window. The pane keeps
  /// that ID, and the window numbers its next pane after it. The applet runs already, so the window
  /// never starts it.
  ///
  /// A window `opening` prepared panes takes its tree and applets from a program's layout, built
  /// before the window exists, as a restored window takes them from a saved layout. It calls
  /// `makeApplet` for none of them and starts no shell beside them. The window set applies the
  /// layout's control modes with `configurePreparedPanes` once it has registered the window.
  public convenience init(
    appearance: AppearanceController, settings: SettingsStore,
    statusCenter: StatusCenter = StatusCenter(),
    identifier: String = "main-window",
    undoPolicy: CloseUndoPolicy = .standard,
    startingIn directory: StartDirectory? = nil,
    commands: CommandRegistry = CommandRegistry(),
    appletTypes: [AppletTypeDeclaration] = [],
    restoring restored: RestoredWindow? = nil,
    startingWith routed: (any Applet)? = nil,
    preservingPane movedPane: NodeID? = nil,
    opening prepared: PreparedWindowPanes? = nil,
    restorers: AppletRestorers = AppletRestorers([]),
    places: PlaceServices = .none,
    paletteExecutor: PaletteWorkExecutor = .production(),
    directories: DirectoryResolver,
    makeApplet: @escaping AppletFactory
  ) throws {
    let content: Content

    if let restored {
      content = .restored(restored)
    } else if let prepared {
      content = .prepared(prepared)
    } else if let routed {
      content = .routed(routed, movedPane: movedPane)
    } else {
      content = .first(try makeApplet(.terminalShell, directory))
    }

    self.init(
      appearance: appearance, settings: settings, statusCenter: statusCenter,
      identifier: identifier, undoPolicy: undoPolicy, commands: commands,
      appletTypes: appletTypes, content: content, restorers: restorers, places: places,
      paletteExecutor: paletteExecutor, directories: directories, makeApplet: makeApplet)
  }

  /// Where a window's first panes come from.
  public enum Content {
    /// A window of a saved layout. Restoring it cannot fail.
    case restored(RestoredWindow)

    /// A program's layout, prepared before the window exists.
    case prepared(PreparedWindowPanes)

    /// One routed pane, or a pane that moved out of another window with its ID.
    case routed(any Applet, movedPane: NodeID?)

    /// A fresh window's first pane.
    case first(any Applet)
  }

  /// Makes a window from content that is already built. It cannot fail, so a window of a saved
  /// layout always opens once the reader has accepted it.
  public init(
    appearance: AppearanceController, settings: SettingsStore,
    statusCenter: StatusCenter = StatusCenter(),
    identifier: String = "main-window",
    undoPolicy: CloseUndoPolicy = .standard,
    commands: CommandRegistry = CommandRegistry(),
    appletTypes: [AppletTypeDeclaration] = [],
    content: Content,
    restorers: AppletRestorers = AppletRestorers([]),
    places: PlaceServices = .none,
    paletteExecutor: PaletteWorkExecutor = .production(),
    directories: DirectoryResolver,
    makeApplet: @escaping AppletFactory
  ) {
    self.directories = directories
    self.paletteExecutor = paletteExecutor
    self.places = places
    self.appearance = appearance
    self.statusCenter = statusCenter
    self.makeApplet = makeApplet
    let restorers = restorers.adding(LauncherApplet.restoration)
    self.restorers = restorers
    self.commands = commands
    self.appletTypes = appletTypes
    ledger = CloseUndoLedger(policy: undoPolicy)
    placement = StatusBarPlacement(store: settings, statusCenter: statusCenter)
    palettePlacement = PalettePlacement(store: settings, statusCenter: statusCenter)

    let contentSize = NSSize(width: 960, height: 640)
    var panes: RestoredPanes?

    switch content {
    case .restored(let restored):
      let built = PaneRestoration.restore(restored, restorers: restorers)
      panes = built
      launchRestored = Set(built.applets.values.map { ObjectIdentifier($0) })
      keptFocus = built.keptFocus
      paneArea = PaneAreaView(
        restoring: built.tree, applets: built.applets, focus: built.focus, size: contentSize)

    case .prepared(let prepared):
      paneArea = PaneAreaView(
        restoring: prepared.tree, applets: prepared.applets, focus: prepared.focus,
        size: contentSize)

    case .routed(let routed, let movedPane):
      paneArea = PaneAreaView(firstApplet: routed, size: contentSize, preservingPane: movedPane)
      if movedPane != nil {
        // A second start would spawn a second shell, or load a second page, in a pane that runs.
        started.insert(ObjectIdentifier(routed))

        // The applet holds closed tabs stamped by the window it left. The next stamp here must
        // pass them, so Reopen Closed still brings back the newest close first.
        lastCloseStamp = routed.closedTabStamps.max() ?? 0
      }

    case .first(let applet):
      paneArea = PaneAreaView(firstApplet: applet, size: contentSize)
    }

    for (pane, intent) in panes?.intents ?? [:] {
      paneControls.remember(intent, for: pane)
    }

    if let panes {
      for (group, record) in panes.records {
        groupRecords.restore(record, for: group)
      }

      restoredGroups = Set(panes.tree.groups.filter { $0.source != nil }.map(\.id))
    }

    contentController = MainContentViewController(
      paneView: paneArea, statusBarEdge: DockEdge(placement.position),
      palette: palettePlacement.value)

    let window = MainWindow(
      contentRect: NSRect(origin: .zero, size: contentSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false)
    window.title = "uniterm"
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.setAccessibilityIdentifier(identifier)
    window.contentViewController = contentController
    window.setContentSize(contentSize)
    window.center()

    super.init(window: window)

    window.delegate = self

    for pane in paneArea.tree.paneIDs {
      if let applet = paneArea.applet(for: pane) { bindHost(of: applet, to: pane) }
    }

    syncPaletteTree()
    refreshControlMarks()

    for (pane, intent) in panes?.intents ?? [:] where intent.isReadable {
      if let exec = intent.exec { try? declareExecDriver(exec, for: pane, restored: true) }
    }

    for applet in paneArea.applets { adopt(applet) }

    paneArea.onAppletPlaced = { [weak self] applet, pane in
      self?.bindHost(of: applet, to: pane)
    }

    paneArea.onZoomChange = { [weak self] in
      guard let self else { return }

      refreshStatusBar()
      commands.menu?.sync()
    }
    knownGroups = Set(paneArea.tree.groups.map(\.id))

    paneArea.onTreeChange = { [weak self] in
      if self?.paneArea.zoom != nil { self?.refreshStatusBar() }
      self?.recordNewGroups()
      self?.refreshControlMarks()
      self?.updateMinimumSize()
      self?.syncPaletteTree()
      self?.updateCommandPaletteInPlace()
      self?.commands.menu?.sync()

      if self?.historyVisible == true {
        self?.showHistory()
      }
    }
    paneArea.onLayoutChange = { [weak self] in
      self?.signalSaveWaits()
      self?.onLayoutChange?()
      self?.schedulePaletteRefresh()
    }
    paneArea.onResponderUpdate = { [weak self] in self?.refreshKeyIndicator() }
    paneArea.onFocusChange = { [weak self] in
      self?.onInspectableChange?()
      self?.refreshStatusBar()
      self?.recordFocusedTab()
      self?.commands.menu?.sync()
    }
    contentController.onLayout = { [weak self] in self?.updateMinimumSize() }
    openWaits.onChange = { [weak self] in
      guard let self else { return }

      contentController.showOpenWaits(openWaits)
      fitOpenWaitBanner()
    }
    contentController.statusBar.onActivate = { [weak self] in self?.dispatch(.toggleMessageHistory)
    }
    contentController.statusBar.onDismiss = { [weak self] in self?.dispatch(.dismissMessage) }
    contentController.statusBar.onCommand = { [weak self] id in self?.dispatch(id) }
    wireCommandPalette()
    wireHistory()
    recordFocusedTab()
    placement.onChange = { [weak self] position in
      self?.contentController.move(.statusBar, to: DockEdge(position))
    }
    palettePlacement.onChange = { [weak self] value in
      self?.paletteSettingsDidChange(to: value)
    }
    updateMinimumSize()

    appearanceToken = appearance.addObserver { [weak self] palette in
      self?.apply(palette)
    }

    statusToken = statusCenter.addObserver { [weak self] in
      self?.statusDidChange()
    }

    refreshStatusBar()

    if let panes, panes.placeholders > 0 {
      let noun = panes.placeholders == 1 ? "pane" : "panes"
      statusCenter.post(
        level: .warning,
        text: "\(panes.placeholders) saved \(noun) could not be restored and kept as they were.")
    }
  }

  isolated deinit {
    if let appearanceToken {
      appearance.removeObserver(appearanceToken)
    }

    if let statusToken {
      statusCenter.removeObserver(statusToken)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Shows the window and gives the marked pane the keyboard.
  ///
  /// The marked pane is read before the window shows. A window that shows into an active app
  /// becomes key at once, and AppKit then hands its responder to the first view that takes one.
  /// The mark follows a key window's responder, so a read after the show would find the pane
  /// AppKit picked, not the one the window was built with.
  public override func showWindow(_ sender: Any?) {
    let marked = paneArea.focusedPane

    super.showWindow(sender)

    contentController.view.layoutSubtreeIfNeeded()
    startPendingApplets()
    paneArea.focus(marked)
  }

  /// True when the window was shown without being made key.
  private(set) var shownWithoutKey = false

  /// Shows the window in front without making it key, so a program's new window never takes the
  /// keyboard while uniterm is in the background.
  func showWindowWithoutKey() {
    let marked = paneArea.focusedPane

    shownWithoutKey = true
    window?.orderFront(nil)

    contentController.view.layoutSubtreeIfNeeded()
    startPendingApplets()
    paneArea.focus(marked)
  }

  private func apply(_ palette: ThemePalette) {
    window?.backgroundColor = palette[.base].nsColor
    contentController.apply(palette)
    paneArea.apply(palette)
  }

  // MARK: Status bar

  /// The window states the bar shows, one compact slot each. The window set owns them and pushes
  /// each change here.
  var windowStates = WindowStates() {
    didSet {
      if windowStates != oldValue { refreshStatusBar() }
    }
  }

  /// The segments the bar shows now. The window owns the message area, the unseen-error
  /// indicator, and a slot for each window state. The applet of the focused pane fills the rest.
  /// The pane model decides which pane that is, not the first responder, so the segments stay put
  /// while the keyboard is in the Settings window or a sheet.
  var statusBarSegments: [BarSegment] {
    StatusBarContent.segments(
      display: statusCenter.display, hasUnseenError: statusCenter.hasUnseenError,
      hasUnseenWarning: statusCenter.hasUnseenWarning, windowStates: windowStates,
      panesHidden: paneArea.zoom != nil && paneArea.paneCount > 1,
      applet: paneArea.applet(for: paneArea.focusedPane)?.segments ?? [])
  }

  private func refreshStatusBar() {
    contentController.statusBar.show(statusBarSegments)
  }

  private func statusDidChange() {
    refreshStatusBar()

    if historyVisible {
      showHistory()
    }
  }

  /// Opens or closes the history. Opening it acknowledges only the rows it shows.
  func setHistoryVisible(_ visible: Bool) {
    guard visible != historyVisible else { return }

    historyVisible = visible

    if !visible {
      contentController.history.releaseKeyboard()
    }

    contentController.setHistoryVisible(visible)

    if visible {
      contentController.view.layoutSubtreeIfNeeded()
      showHistory()
    }
  }

  private func showHistory() {
    contentController.history.show(
      statusCenter.history, loss: statusCenter.loss,
      panes: statusCenter.queue.historyPanes())
  }

  private func wireHistory() {
    let history = contentController.history

    history.isPaneOpen = { [weak self] id in
      self?.contains(pane: NodeID(rawValue: id)) ?? false
    }
    history.onExposed = { [weak self] ids in
      self?.statusCenter.acknowledge(ids: ids)
    }
    history.onAcknowledgeLoss = { [weak self] in
      self?.statusCenter.acknowledgeLoss()
    }
    history.onFocusPane = { [weak self] id in
      self?.focusPaneFromHistory(id) ?? false
    }
    history.onReleaseKeyboard = { [weak self] in
      guard let self else { return }

      paneArea.focus(paneArea.focusedPane, keyboard: !isPaletteVisible)
    }
    history.isObserved = { [weak self] in
      self?.windowShowsContent() ?? false
    }

    NotificationCenter.default.addObserver(
      self, selector: #selector(windowOcclusionChanged),
      name: NSWindow.didChangeOcclusionStateNotification, object: window)
  }

  /// Replaces the window check in tests, which never show their windows.
  var windowShowsContentOverride: (() -> Bool)?

  /// Says whether the window can show its content to the user. A minimized window and one that
  /// other windows cover cannot, so the history acknowledges nothing in it.
  func windowShowsContent() -> Bool {
    if let windowShowsContentOverride { return windowShowsContentOverride() }

    guard let window else { return false }

    return !window.isMiniaturized && window.occlusionState.contains(.visible)
  }

  /// A window that becomes visible again shows its history rows, so they count as read now.
  @objc private func windowOcclusionChanged() {
    if historyVisible {
      contentController.history.reportExposure()
    }
  }

  /// Opens the history if it is closed, then gives it the keyboard. The user asked for this, so it
  /// is the one way the panel takes the keyboard from a pane.
  func focusHistory() {
    setHistoryVisible(true)
    contentController.history.engageKeyboard()
  }

  /// Moves focus to the pane a history row came from. The ID is resolved again here, so a pane that
  /// closed since the row was drawn is not reached. This never reopens a pane or runs anything.
  /// Returns false when the pane is gone.
  @discardableResult
  func focusPaneFromHistory(_ id: UInt64) -> Bool {
    let pane = NodeID(rawValue: id)

    guard contains(pane: pane) else { return false }

    paneArea.focus(pane, keyboard: !isPaletteVisible)
    return true
  }

  func refreshMinimumSize() {
    updateMinimumSize()
  }

  /// Tells whether the window is in full screen. Tests replace it.
  var isFullScreen: @MainActor (NSWindow) -> Bool = { $0.styleMask.contains(.fullScreen) }

  /// The window's frame before and after it grew to make room for the banner of files that wait.
  private var grownForBanner: (before: NSRect, after: NSRect)?

  /// The window's frame without the room it grew for the banner. A saved layout holds it, and new
  /// windows are placed from it.
  var restingFrame: NSRect {
    guard let window else { return .zero }

    return frameBeforeBanner(window) ?? window.frame
  }

  /// The frame a grown window goes back to. A window the user only moved keeps its top edge where
  /// they put it, and gets its height back. Nil when the window did not grow, when the user resized
  /// it, or when its panes now need the room.
  private func frameBeforeBanner(_ window: NSWindow) -> NSRect? {
    guard let grown = grownForBanner, window.frame.size == grown.after.size else { return nil }

    var frame = grown.before

    if window.frame != grown.after {
      frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
    }

    let banner = contentController.openWaitBanner
    let freed = banner.isHidden ? 0 : banner.frame.height
    let taken = window.frame.height - frame.height

    guard paneArea.frame.height + freed - taken >= paneArea.minimumSize.height - 0.5 else {
      return nil
    }

    return frame
  }

  /// Grows a window too short to hold both the banner and its panes, so that no pane is cut off
  /// while the banner shows. It goes back once the banner does.
  private func fitOpenWaitBanner() {
    guard let window, !isFullScreen(window) else { return }

    contentController.view.layoutSubtreeIfNeeded()

    guard !contentController.openWaitBanner.isHidden else {
      if let frame = frameBeforeBanner(window) {
        window.setFrame(frame, display: true)
        contentController.view.layoutSubtreeIfNeeded()
      }

      grownForBanner = nil
      updateMinimumSize()

      return
    }

    let short = paneArea.minimumSize.height - paneArea.frame.height

    guard short > 0 else { return }

    var frame = window.frame
    frame.origin.y -= short
    frame.size.height += short

    if let visible = visibleFrameProvider(window) {
      frame.size.height = min(frame.height, max(visible.height, window.frame.height))
      frame.origin.y = max(frame.origin.y, min(visible.minY, window.frame.minY))
    }

    guard frame != window.frame else { return }

    let before = restingFrame
    window.setFrame(frame, display: true)
    contentController.view.layoutSubtreeIfNeeded()
    grownForBanner = (before, window.frame)
    updateMinimumSize()
  }

  /// The banner may have come or gone while the window was in full screen, where it cannot grow.
  /// Full screen gives the window back the frame it had, so it is settled here.
  public func windowDidExitFullScreen(_ notification: Notification) {
    fitOpenWaitBanner()
  }

  /// The window never shrinks below what the tree needs. The tree's minimum is for the pane area
  /// alone, so the title bar and the docked regions add to it.
  private func updateMinimumSize() {
    guard let window else { return }

    let tree = paneArea.minimumSize
    var minimum = NSSize(
      width: tree.width, height: tree.height + contentController.chromeHeight)

    // A tree that needs more than the screen offers still opens. The layout holds each pane at its
    // minimum and overflows, and the user closes panes or moves focus by keyboard.
    if let visible = visibleFrameProvider(window) {
      let room = window.contentRect(forFrameRect: visible).size
      minimum = NSSize(
        width: min(minimum.width, room.width), height: min(minimum.height, room.height))
    }

    if window.contentMinSize != minimum {
      window.contentMinSize = minimum
    }
  }

  private func startPendingApplets() {
    for applet in paneArea.applets where started.insert(ObjectIdentifier(applet)).inserted {
      applet.start(
        origin: launchRestored.remove(ObjectIdentifier(applet)) != nil ? .restore : .user)
    }
  }

  // MARK: Panes

  /// The panes in reading order. Tests and the UI read it.
  public var paneIDs: [NodeID] { paneArea.tree.paneIDs }

  var focusedPane: NodeID { paneArea.focusedPane }

  /// Hands the applet a host bound to its pane, as the pane takes the applet. The host keeps the
  /// pane's ID for good, so the applet's messages keep their origin after the pane closes. A
  /// launcher swap gives the new applet a host bound to the same pane.
  ///
  /// The window holds each host for as long as its applet lives. Entries for applets that are gone
  /// are dropped here, so the table stays as small as the applets that can still post.
  ///
  /// The applet learns its pane's control here too, before anything can start it. The badge's
  /// actions are wired to the pane at the same time.
  private func bindHost(of applet: any Applet, to pane: NodeID) {
    hosts = hosts.filter { $0.value.applet != nil }

    let host = PaneStatusHost(pane: pane, applet: applet, window: self)
    hosts[ObjectIdentifier(applet)] = HostEntry(applet: applet, host: host)
    applet.host = host
    applet.controlDidChange(paneControls.control(of: pane))
    applet.authorityDidChange(paneAuthority(for: pane, applet: applet))
    applet.shareResults(resultBudget)

    paneArea.paneView(for: pane)?.onControlAction = { [weak self] action in
      self?.runControlAction(action, on: pane)
    }
    paneArea.paneView(for: pane)?.currentControlMark = { [weak self] in
      self?.controlMark(for: pane)
    }
    paneArea.paneView(for: pane)?.onExecAction = { [weak self] in
      guard let self else { return }

      // The strip's button is Resume while the driver is suspended, and Run or Restart otherwise.
      if execAttachments[pane]?.channel?.suspension.isSuspended == true {
        resume(.driver(pane))
      } else {
        runExecDriver(pane)
      }
    }
    paneArea.paneView(for: pane)?.loadFailure = nil
    paneArea.paneView(for: pane)?.onChooseAnother = { [weak self] in
      self?.chooseAnotherFile(in: pane)
    }
    paneArea.paneView(for: pane)?.tabMenu = { [weak self] in
      guard let self, let tab = paneStandInTab(of: pane) else { return nil }

      return tabMenu(for: pane, tab: tab)
    }
    paneArea.paneView(for: pane)?.execStatus = execStatus(of: pane)
    drawPaneMarkers(of: applet, in: pane)

    if paletteIngested[pane]?.applet !== applet { ingestPaletteTabs(of: applet, in: pane) }
  }

  /// Redraws the pane markers of the pane that holds the applet.
  private func refreshPaneMarkers(of applet: any Applet) {
    guard let pane = paneArea.tree.paneIDs.first(where: { paneArea.applet(for: $0) === applet })
    else { return }

    drawPaneMarkers(of: applet, in: pane)
  }

  /// Draws the markers of the applet's one tab beside the pane's badge, while the pane has no tab
  /// bar. It reads only the published tabs, so it never feeds back into the control marks.
  func drawPaneMarkers(of applet: any Applet, in pane: NodeID) {
    paneArea.paneView(for: pane)?.paneMarkers = Self.paneLevelMarkers(
      of: applet.publishedTabs, driverNames: driverNames(for: pane))
  }

  /// The markers a pane draws beside its badge: those of its one tab while no bar shows, and a
  /// chip for the drivers. A driver is bound to the pane, not to a tab, so its chip shows whatever
  /// the tabs. A one-tab applet usually publishes it already. The names join the chip the tab has,
  /// and none shows twice.
  static func paneLevelMarkers(of tabs: AppletTabList, driverNames: [String]) -> [AppletMarker] {
    var markers = AppletMarkerSet(tabs.paneLevelTab?.markers.ordered ?? [])

    if !driverNames.isEmpty {
      let published = markers[.chip]?.controllers ?? []

      markers.insert(
        AppletMarker(
          kind: .chip, controllers: published + driverNames.filter { !published.contains($0) }))
    }

    return markers.ordered
  }

  /// Makes the applet ready for the window. A launcher also learns how to open its choice, and gets
  /// the place search the app gave the window.
  private func adopt(_ applet: any Applet) {
    if let launcher = applet as? LauncherApplet {
      launcher.launcher.offerPlaces(places)

      launcher.onChoose = { [weak self, weak launcher] choice in
        guard let self, let launcher else { return }

        try replace(launcher, with: choice)
      }
    }
  }

  /// The directory the focused pane's applet reports, for a pane opened from it.
  var focusedDirectory: String? {
    directory(of: focusedPane)
  }

  /// The directory a pane's applet reports, for a pane opened from it.
  func directory(of pane: NodeID) -> String? {
    paneArea.applet(for: pane)?.currentDirectory
  }

  /// Splits `pane` and starts the chosen applet in the new one, in the directory `pane` reports.
  /// Returns nil when the pane is too small, or the applet could not start. Either way the status
  /// bar says why.
  @discardableResult
  func openPane(_ choice: AppletChoice, axis: Axis, from pane: NodeID) -> NodeID? {
    openPane(choice, axis: axis, from: pane, directory: directory(of: pane).map { .held($0) })
  }

  /// As `openPane(_:axis:from:)`, with the directory the new pane starts in named by the caller.
  /// A nil directory leaves the start to the applet's factory.
  @discardableResult
  func openPane(
    _ choice: AppletChoice, axis: Axis, from pane: NodeID, directory: StartDirectory?
  ) -> NodeID? {
    contentController.view.layoutSubtreeIfNeeded()

    let applet: any Applet
    do {
      applet = try makeApplet(choice, directory)
    } catch {
      statusCenter.post(
        level: .error,
        text: "The pane did not open: \(error.localizedDescription)"
      )
      return nil
    }

    return place(applet, axis: axis, from: pane)
  }

  // MARK: Routed panes

  /// True when a routed pane may split this window. A window with a sheet attached holds the
  /// user's attention, so it counts as having no room.
  public var acceptsRoutedPane: Bool { paneActionsEnabled }

  /// True when the pane is in this window.
  public func contains(pane: NodeID) -> Bool {
    paneArea.tree.paneIDs.contains(pane)
  }

  /// True while the pane is in the window and the window has not closed its panes. A flow that
  /// waited on a check looks at this once the check answers.
  func stands(pane: NodeID) -> Bool {
    !panesClosed && contains(pane: pane)
  }

  /// The pane with the largest area, the first in reading order on a tie.
  public func largestPane() -> NodeID? {
    contentController.view.layoutSubtreeIfNeeded()

    let frames = paneArea.tree.layout(in: paneArea.bounds.size).frames
    var best: (pane: NodeID, area: CGFloat)?

    for pane in paneArea.tree.paneIDs {
      guard let frame = frames[pane] else { continue }

      let area = frame.width * frame.height

      if area > (best?.area ?? -1) {
        best = (pane, area)
      }
    }

    return best?.pane
  }

  /// The axis a split of `pane` uses, or nil when no axis has room. A requested axis is used only
  /// when it fits. Without one, a wide pane splits side by side and a tall one is stacked, and the
  /// other axis is the fallback.
  func splitAxis(for pane: NodeID, requested: Axis?) -> Axis? {
    contentController.view.layoutSubtreeIfNeeded()

    if let requested { return paneArea.canSplit(pane, requested) ? requested : nil }

    let frame = paneArea.tree.layout(in: paneArea.bounds.size).frames[pane]
    let wide = (frame?.width ?? 0) >= (frame?.height ?? 0)
    let axes: [Axis] = wide ? [.row, .column] : [.column, .row]

    return axes.first { paneArea.canSplit(pane, $0) }
  }

  /// Splits `pane` and puts a routed applet in the new pane, which takes focus unless `focus` is
  /// false, as for a file that answered after the user moved on. The new pane is
  /// disconnected: it joins no group a controller owns, and no pane's source is replaced.
  ///
  /// Returns nil, and leaves the applet untouched for the caller, when the window has a sheet, the
  /// pane is not here, or there is no room in either direction.
  @discardableResult
  public func placeRouted(_ applet: any Applet, beside pane: NodeID, focus: Bool = true)
    -> NodeID?
  {
    guard paneActionsEnabled, contains(pane: pane) else { return nil }

    contentController.view.layoutSubtreeIfNeeded()

    let frame = paneArea.tree.layout(in: paneArea.bounds.size).frames[pane]
    let wide = (frame?.width ?? 0) >= (frame?.height ?? 0)
    let axes: [Axis] = wide ? [.row, .column] : [.column, .row]

    guard let axis = axes.first(where: { paneArea.canSplit(pane, $0) }) else { return nil }

    adopt(applet)

    let previous = paneArea.focusedPane
    let created: NodeID
    do {
      created = try paneArea.split(pane, axis, adding: applet)
    } catch {
      applet.host = nil
      hosts[ObjectIdentifier(applet)] = nil
      return nil
    }

    startPendingApplets()

    if focus {
      paneArea.focus(created)
    } else {
      // Only the mark goes back. Asking the pane for the keyboard would move it inside the pane, as
      // from a browser's address bar to its page.
      paneArea.focus(previous, keyboard: false)
    }

    return created
  }

  /// Adds a tab for each routed file to the pane the walk chose, in order, and moves focus there.
  /// The pane's applet adds them as it adds the user's own picks, so the last file ends selected.
  /// Without `focus`, the tabs join behind the selected one and nothing moves.
  /// Returns the adds, or nil when the pane is gone or holds no tabs, and nothing was added.
  func addRoutedTabs(_ files: [WalkItem], to pane: NodeID, focus: Bool = true)
    -> [Task<Void, Never>]?
  {
    guard contains(pane: pane), let adding = paneArea.applet(for: pane) as? any TabAdding else {
      return nil
    }

    let adds = files.map {
      adding.addTab(chosen: $0.source, startDirectory: $0.startDirectory, behind: !focus)
    }

    if focus { paneArea.focus(pane, keyboard: !isPaletteVisible) }

    return adds
  }

  /// Adds a tab for a program's routed file to a pane the program named, and moves focus there, as
  /// a routed tab of the user's does. The program owns the tab. Returns nil, and adds nothing, when
  /// the pane is gone or holds no tabs.
  func addProgramTab(
    _ file: URL, startDirectory: String, to pane: NodeID, for owner: GroupOwner
  ) -> AppletTabID? {
    guard contains(pane: pane), let adding = paneArea.applet(for: pane) as? any TabAdding else {
      return nil
    }

    let tab = adding.addTab(
      opening: file, startDirectory: startDirectory, for: AppletCaller(grant: owner.description))

    // The mark is the host's fact, so the applet never infers it from the caller.
    if self.owner(of: pane) == owner {
      (adding as? any GroupMarkedTabAdding)?.markTabOpenedByGroupOwner(tab)
    }

    paneArea.focus(pane, keyboard: !isPaletteVisible)

    return tab
  }

  /// Splits the pane with the largest area in the current layout and puts a routed applet in the
  /// new pane. A nil return means the window refused: it has a sheet, or the largest pane has no
  /// room to split. The applet is untouched then, and the caller keeps it.
  @discardableResult
  public func placeRoutedInLargestPane(_ applet: any Applet, focus: Bool = true) -> NodeID? {
    guard let pane = largestPane() else { return nil }

    return placeRouted(applet, beside: pane, focus: focus)
  }

  /// Splits `pane` and puts a launcher in the new one, which takes the keyboard. The launcher
  /// remembers the directory `pane` reports and starts what it opens there.
  @discardableResult
  func openLauncher(axis: Axis, from pane: NodeID) -> NodeID? {
    contentController.view.layoutSubtreeIfNeeded()

    return place(LauncherApplet(directory: directory(of: pane)), axis: axis, from: pane)
  }

  private func place(_ applet: any Applet, axis: Axis, from pane: NodeID) -> NodeID? {
    adopt(applet)

    let created: NodeID
    do {
      created = try paneArea.split(pane, axis, adding: applet)
    } catch {
      applet.close()
      postNoRoom()
      return nil
    }

    startPendingApplets()
    paneArea.focus(created)
    return created
  }

  /// Splits `pane` for a controller and starts the chosen applet in the new pane, which joins the
  /// controller's group. The new pane starts with `access`, which its applet type must support,
  /// and its applet learns that before it starts. Returns nil when the type does not support the
  /// access, the pane is too small, or the applet could not start. A refusal of the access
  /// builds nothing.
  ///
  /// A program with no pane of its own splits with `sourceless` set. Its group then wraps only the
  /// new pane, and never the pane it split, which is the user's or an earlier pane of its own.
  @discardableResult
  func openPane(
    _ choice: AppletChoice, typeID: String, axis: Axis, from pane: NodeID,
    directory: StartDirectory?,
    owner: GroupOwner, access: PaneAccessMode, sourceless: Bool = false
  ) -> NodeID? {
    let combination = ControlCombination(access: access, driver: .none)

    guard
      AppletTypeDeclaration.supportedControl(forType: typeID, in: appletTypes).contains(
        combination)
    else { return nil }

    contentController.view.layoutSubtreeIfNeeded()

    let applet: any Applet
    do {
      applet = try makeApplet(choice, directory)
    } catch {
      statusCenter.post(level: .error, text: "The pane did not open: \(error.localizedDescription)")
      return nil
    }

    return placeOwned(
      applet, typeID: typeID, axis: axis, from: pane, owner: owner, access: access,
      sourceless: sourceless)
  }

  /// Splits `pane` for a program and puts an applet it already made in the new pane, which joins
  /// the program's group and takes focus, as `openPane` does. The applet is closed, and nil comes
  /// back, when its type does not support `access` or the split finds no room. No window opens.
  @discardableResult
  func placeOwned(
    _ applet: any Applet, typeID: String, axis: Axis, from pane: NodeID, owner: GroupOwner,
    access: PaneAccessMode, sourceless: Bool = false
  ) -> NodeID? {
    guard
      AppletTypeDeclaration.supportedControl(forType: typeID, in: appletTypes).contains(
        ControlCombination(access: access, driver: .none))
    else {
      applet.close()
      return nil
    }

    contentController.view.layoutSubtreeIfNeeded()

    adopt(applet)

    let created: NodeID
    do {
      created =
        sourceless
        ? try paneArea.split(pane, axis, adding: applet, forSourceless: owner)
        : try paneArea.split(pane, axis, adding: applet, for: owner)
    } catch {
      applet.close()
      postNoRoom()
      return nil
    }

    if access != .disconnected {
      applet.controlDidChange(paneControls.set(access, for: created))
    }

    adoptFirstTab(of: applet, for: owner, controlled: access != .disconnected)

    refreshControlMarks()
    startPendingApplets()
    paneArea.focus(created)
    return created
  }

  /// Makes the only pane of a new window the first pane of a program with no pane of its own. The
  /// pane joins a group the program owns, and starts with `access`, which its applet type must
  /// support. Returns nil when the window holds more than one pane or the type refuses the access.
  func claimOnlyPane(typeID: String, for owner: GroupOwner, access: PaneAccessMode) -> NodeID? {
    guard paneIDs.count == 1, let pane = paneIDs.first,
      let applet = paneArea.applet(for: pane),
      AppletTypeDeclaration.supportedControl(forType: typeID, in: appletTypes).contains(
        ControlCombination(access: access, driver: .none)),
      paneArea.startGroup(around: pane, for: owner)
    else { return nil }

    if access != .disconnected {
      applet.controlDidChange(paneControls.set(access, for: pane))
    }

    adoptFirstTab(of: applet, for: owner, controlled: access != .disconnected)

    refreshControlMarks()

    return pane
  }

  /// Records the program as the owner of a new pane's first tab. An applet whose owners end with any
  /// change of control is adopted only once its pane is controlled. A viewer's owners survive the
  /// change, so its first tab is the program's from creation, enabled or disconnected.
  ///
  /// The first tab carries the group owner's mark whatever the control, since the mark records who
  /// opened the tab and grants nothing.
  func adoptFirstTab(of applet: any Applet, for owner: GroupOwner, controlled: Bool) {
    guard let owning = applet as? any TabOwning else { return }

    owning.markFirstTabOpenedByGroupOwner()

    guard controlled || owning.ownersSurviveControlChange else { return }

    owning.adoptFirstTab(for: AppletCaller(grant: owner.description))
  }

  /// Gives the tabs of each member pane to the owner of the group it just joined. A viewer gives
  /// every tab it holds. A terminal or browser gives the tabs marked as opened by the group's
  /// owner, and only while the pane is remote-controlled. A member that is disconnected gets its
  /// marked tabs when the user enables it, through `handBackMarkedTabs(of:to:)`. Enable and Run
  /// hand a viewer nothing.
  func handOverTabs(ofMembers members: [NodeID], to owner: GroupOwner) {
    let grant = AppletCaller(grant: owner.description)

    for member in members {
      (paneArea.applet(for: member) as? any ViewerTabOwning)?.handOverTabs(to: grant)

      handBackMarkedTabs(of: member, to: owner)
    }
  }

  /// Gives a pane's marked tabs to the owner of its group, when the pane is remote-controlled. A
  /// change of control clears the owners of a terminal or a browser, so this runs after every
  /// change that leaves the pane controlled. While the pane is disconnected its marked tabs have
  /// no owner, so nothing here reaches it.
  func handBackMarkedTabs(of pane: NodeID, to owner: GroupOwner?) {
    guard let owner, control(of: pane).access == .remoteControlled,
      let applet = paneArea.applet(for: pane) as? any GroupMarkedTabOwning
    else { return }

    applet.handMarkedTabs(to: AppletCaller(grant: owner.description))
  }

  /// The panes of the groups `owner` owns in this window, as members, oldest first.
  func memberPanes(ofOwner owner: GroupOwner) -> [NodeID] {
    let members = paneArea.tree.groups.filter { $0.owner == owner }.flatMap(\.members)

    return Set(members).filter(contains(pane:)).sorted { $0.rawValue < $1.rawValue }
  }

  // MARK: Layout requests

  /// Checks the layout against the tree as it is now, then builds the applets it opens, one per
  /// slot. A layout the tree refuses builds nothing. Nothing is placed or started, and the tree
  /// does not change. Each applet must be of a type that supports the control asked of it, and
  /// one that takes a driver must take commands.
  ///
  /// A new pane with no directory starts in the one the anchor reports. Any failure closes every
  /// applet built and throws.
  func stageLayout(
    _ request: LayoutRequest, anchor: NodeID, owner: GroupOwner,
    resolved: [String: ResolvedDirectory]
  ) throws(ScriptCallError) -> StagedLayout {
    contentController.view.layoutSubtreeIfNeeded()

    var candidate = paneArea.tree

    do {
      _ = try candidate.layOut(
        request.plan, anchoredAt: anchor, for: owner, slots: request.panes.count,
        in: paneArea.bounds.size)
    } catch {
      throw questionsPaneBlocks(error) ?? Self.layoutFailure(error)
    }

    let staged = StagedLayout(request: request, anchor: anchor, owner: owner)
    let start = directory(of: anchor).map { StartDirectory.held($0) }

    for pane in request.panes {
      let applet: any Applet

      do {
        let named = pane.directory.flatMap { resolved[$0] }.map { StartDirectory.resolved($0) }

        applet = try makeApplet(pane.choice, named ?? start)
      } catch {
        staged.discard()
        throw .refused("a \(pane.kind) pane did not open: \(error.localizedDescription)")
      }

      staged.applets.append(applet)

      let supported = AppletTypeDeclaration.supportedControl(
        forType: applet.typeID, in: appletTypes)

      guard supported.contains(pane.combination),
        pane.exec == nil || applet is any AppletCommandHandling
      else {
        staged.discard()
        throw .refused("a \(pane.kind) pane does not support \(pane.combination) control")
      }
    }

    return staged
  }

  func configurePreparedPanes(_ prepared: PreparedWindowPanes) {
    applyLayoutControls(prepared.requests, to: prepared.tree.paneIDs, owner: prepared.owner)
  }

  private func applyLayoutControls(
    _ requests: [LayoutRequest.NewPane], to panes: [NodeID], owner: GroupOwner
  ) {
    for (pane, request) in zip(panes, requests) {
      guard let applet = paneArea.applet(for: pane) else { continue }

      if request.access != .disconnected {
        applet.controlDidChange(paneControls.set(request.access, for: pane))
      }

      adoptFirstTab(of: applet, for: owner, controlled: request.access != .disconnected)

      if let exec = request.exec {
        do {
          try declareExecDriver(exec, for: pane)
        } catch {
          statusCenter.post(level: .warning, text: "A pane's driver could not attach: \(error).")
        }
      }
    }

    refreshControlMarks()
  }

  /// Publishes a staged layout: the tree changes, each new pane takes its applet and its control,
  /// a declared driver attaches inert, the new applets start, and the last new pane takes focus,
  /// as the last of the user's splits would. The tree checks the layout again against the tree as
  /// it is now, so a change while the layout was staged refuses it. Returns the pane at each leaf
  /// of the layout, in order.
  ///
  /// The caller checks the controller's authority right before it calls this, with nothing
  /// suspended between. A driver runs only once the user chooses Run, so no program starts here.
  /// A refusal closes every staged applet and changes nothing.
  func publish(_ staged: StagedLayout) throws(ScriptCallError) -> [NodeID] {
    guard paneActionsEnabled else {
      staged.discard()
      throw .refused("the window is waiting for an answer to a question")
    }

    let request = staged.request

    for applet in staged.applets { adopt(applet) }

    contentController.view.layoutSubtreeIfNeeded()

    let outcome: PaneLayoutOutcome

    do {
      outcome = try paneArea.layOut(
        request.plan, anchoredAt: staged.anchor, for: staged.owner, adding: staged.applets)
    } catch {
      staged.discard()
      throw questionsPaneBlocks(error) ?? Self.layoutFailure(error)
    }

    staged.published = true

    applyLayoutControls(request.panes, to: outcome.created, owner: staged.owner)
    startPendingApplets()

    if let last = outcome.created.last { paneArea.focus(last) }

    return outcome.panes(of: request.plan)
  }

  static func layoutFailure(_ error: any Error) -> ScriptCallError {
    switch error {
    case PaneLayoutError.refused(let reason): return .refused(reason)
    case PaneLayoutError.unownedContent: return .refused(String(describing: error))
    case PaneLayoutError.noRoom: return .refused("the layout does not fit in the window")
    case PaneTreeError.unknownPane: return .notFound("the pane is not open in that window")
    default: return .failed("the layout failed: \(error)")
    }
  }

  /// Runs the choice in the launcher's pane. The pane keeps its ID and its place, and the launcher
  /// closes. It throws before anything changes when the choice cannot start, so the launcher stays
  /// and shows the reason.
  ///
  /// The launcher is the one place the user makes an empty viewer, so only here is a viewer told
  /// the user created its pane. It then shows the open panel, as its New Tab does.
  private func replace(_ launcher: LauncherApplet, with choice: AppletChoice) throws {
    guard let pane = paneArea.paneID(for: launcher) else { return }

    let applet = try makeApplet(choice, launcher.currentDirectory.map { .held($0) })
    adopt(applet)

    guard let replaced = paneArea.replace(pane, with: applet) else {
      applet.close()
      return
    }

    started.remove(ObjectIdentifier(replaced))
    replaced.close()

    startPendingApplets()
    paneArea.focus(pane)
    refreshStatusBar()

    (applet as? any FirstFileAsking)?.userCreatedPane()
  }

  private func postNoRoom() {
    statusCenter.post(
      level: .warning, text: "There is not enough room to split this pane.")
  }

  /// A sheet, such as a close question or a clipboard question, holds the window's attention. Pane
  /// actions wait until it is answered. Cmd-W does not cancel a sheet, and Escape does.
  var paneActionsEnabled: Bool {
    window?.attachedSheet == nil
  }

  /// Splits `pane`, or says there is no room. The new pane holds a launcher.
  func requestSplit(_ axis: Axis, from pane: NodeID?) {
    guard paneActionsEnabled, let pane else { return }

    contentController.view.layoutSubtreeIfNeeded()

    guard paneArea.canSplit(pane, axis) else {
      postNoRoom()
      return
    }

    openLauncher(axis: axis, from: pane)
  }

  // MARK: Moving panes

  /// True when the pane can move into a window of its own. A pane whose applet ended stays put,
  /// since there is nothing live to move.
  ///
  /// Only the user's Pop Out Pane command reaches this. No script call and no driver request names
  /// a window command, so no controller can ask for a move.
  func canPopOutPane(_ pane: NodeID?) -> Bool {
    guard paneActionsEnabled, pendingGuard == nil, windowSet?.canPopOutPane == true,
      let pane, let applet = paneArea.applet(for: pane)
    else { return false }

    return !exitedApplets.contains(ObjectIdentifier(applet))
  }

  func popOutPane(_ pane: NodeID?) {
    guard canPopOutPane(pane), let pane else { return }

    do {
      try windowSet?.popOutPane(pane, from: self)
    } catch {
      statusCenter.post(
        level: .warning, text: "The pane did not pop out: \(error.localizedDescription)")
    }
  }

  /// Hands a live pane over to the window that holds it now. The destination owns the applet's
  /// host already, and has yet to show its window.
  ///
  /// The pane keeps what it is. That is its applet, its tabs, its running sessions, and the exec
  /// driver it declares, which waits idle in the destination as a reopened pane's does.
  ///
  /// Every authority over the pane names this window and this pane, so each one ends here. That
  /// covers the controllers acting from the pane, its driver's run, its pending questions, its
  /// control mode, and the forms a Questions pane holds. A pane that leaves its group leaves the
  /// group's authority too. The move records no close, since the pane is still open, so nothing in
  /// this window can reopen it.
  ///
  /// The controllers go first. Reporting the sessions ends their roots here, and a controller is
  /// found by the root it acts from.
  ///
  /// The host also binds a connection to the pane it acted from. One that this misses is refused
  /// in the new window, though the same root runs there.
  ///
  /// The pane's saved control moves with it, as its exec declaration does.
  func releaseMovedPane(_ pane: NodeID, applet: any Applet, to destination: MainWindowController) {
    let sourcedHere = controllerAuthority?.controllers(actingFrom: scriptWindowID, pane: pane)
    if let sourcedHere, !sourcedHere.isEmpty { controllerAuthority?.revokeControllers(sourcedHere) }

    (applet as? QuestionsApplet)?.didMoveToAnotherWindow()

    let declaration = execAttachments[pane]?.declaration
    let carried = savedControl(of: pane)
    let refocus: NodeID?

    if paneArea.paneCount == 1 {
      paneArea.detachLastPaneForMove(pane)
      refocus = nil
    } else {
      guard let removed = try? paneArea.remove(pane) else {
        preconditionFailure("a pane in a window with other panes can be removed")
      }

      refocus = removed.refocus
    }

    started.remove(ObjectIdentifier(applet))
    hosts.removeValue(forKey: ObjectIdentifier(applet))
    execAttachments[pane]?.channel?.close()
    execPaneClosed(pane)
    askerPaneMoved(pane)
    paneControls.forget(pane)
    placeIdentities.forget(pane: pane, in: scriptWindowID)
    statusCenter.paneClosed(id: pane.rawValue)
    refreshControlMarks()

    // The host keeps a pane's roots oldest first, and a grant binds to the newest one that runs.
    // Reporting them in that order keeps the pick.
    let sessions = sessionTabs.filter { $0.value.pane == pane }
      .sorted { ($0.key.started, $0.key.pid) < ($1.key.started, $1.key.pid) }

    for (identity, session) in sessions {
      sessionTabs[identity] = nil
      onSessionEnded?(scriptWindowID, pane, session.tab, identity.pid, identity.started)
      destination.applet(
        applet, in: pane, sessionStarted: session.tab, pid: identity.pid, started: identity.started,
        generation: session.generation)
    }

    if let declaration {
      do {
        try destination.declareExecDriver(declaration, for: pane)
      } catch {
        destination.statusCenter.post(
          level: .warning, text: "The pane\u{2019}s exec driver did not move with it: \(error).")
      }
    }

    destination.carry(carried, to: pane)

    if let refocus { paneArea.focus(refocus, keyboard: !isPaletteVisible) }
  }

  // MARK: Closing panes

  /// Closes one pane. Its space goes to its neighbors. The last pane closes the window.
  ///
  /// A close is a close, however it happens. A pane the user closes and a pane whose applet ended
  /// on its own both end the applet at once and put its description on the reopen list. Only a
  /// pane the user closes while a save is under way in it waits first, and only one that holds
  /// unsaved work, or runs something, asks first. A launcher has nothing to reopen.
  func closePane(_ pane: NodeID, appletEnded: Bool) {
    guard let applet = paneArea.applet(for: pane) else { return }

    guard paneArea.paneCount > 1 else {
      closeLastPane()
      return
    }

    if applet is LauncherApplet {
      discard(pane)
    } else if appletEnded || exitedApplets.contains(ObjectIdentifier(applet)) {
      describeAndClose(pane)
    } else if !applet.unsavedWork.isEmpty || !applet.savesUnderWay.isEmpty {
      askAboutUnsaved(pane, applet: applet)
    } else if applet.isRunningSomething {
      askBeforeClosing(pane, applet: applet)
    } else {
      describeAndClose(pane)
    }
  }

  /// Waits for a pane's saves, then asks Save, Don't Save, or Cancel for it. Once the work is
  /// saved or let go, the close goes on as any other, asking about a running program when there is
  /// one.
  private func askAboutUnsaved(_ pane: NodeID, applet: any Applet) {
    guard pendingGuard == nil else { return }

    let settlement = settlement(
      for: { [weak self] in self?.paneArea.applet(for: pane) === applet ? [applet] : [] },
      title: "Save changes before closing this pane?",
      waitDetail: { [weak self] in
        // A pane that became the last one closes the window, which keeps nothing to reopen.
        self?.paneArea.paneCount == 1
          ? Self.windowWaitDetail
          : "Close and Stop Saving stops each write before it replaces its file. The edits then "
            + "stay only for Reopen, until uniterm quits."
      },
      stoppedEditsAreLost: { [weak self] in self?.paneArea.paneCount == 1 })

    pendingGuard = Task { @MainActor [weak self] in
      let mayClose = await settlement.run()

      guard let self else { return }

      pendingGuard = nil

      guard mayClose, paneArea.applet(for: pane) === applet else { return }

      if applet.isRunningSomething {
        askBeforeClosing(pane, applet: applet)
      } else if paneArea.paneCount > 1 {
        describeAndClose(pane)
      } else {
        window?.close()
      }
    }
  }

  /// What in this window holds unsaved work, as a dialog names it.
  public var unsavedLabels: [String] {
    paneArea.applets.flatMap { $0.unsavedWork.map(\.label) }
  }

  /// True when a close of the window has work to wait for or to ask about. A save can run over a
  /// tab that holds no unsaved edit, as after an undo.
  private var hasWorkToSettle: Bool {
    paneArea.applets.contains { !$0.unsavedWork.isEmpty || !$0.savesUnderWay.isEmpty }
  }

  /// The settlement of a close of `applets`, which waits and asks on this window.
  private func settlement(
    for applets: @escaping () -> [any Applet], title: String,
    waitDetail: @escaping () -> String, stoppedEditsAreLost: @escaping () -> Bool
  ) -> UnsavedSettlement {
    UnsavedSettlement(
      parties: { applets().map { UnsavedParty($0) } }, waitDetail: waitDetail,
      stopTitle: "Close and Stop Saving", lifetime: closeLifetime,
      awaitSaves: { [weak self] wait, lifetime in
        await self?.awaitSaves(wait, lifetime: lifetime) ?? .cancel
      },
      ask: { [weak self] listed, stopped in
        guard let self else { return .cancel }

        let lost = stoppedEditsAreLost() ? UnsavedQuestion.lostEdits(of: stopped) : ""
        let question = UnsavedQuestion(
          title: title, detail: "Your changes are lost if you don\u{2019}t save them." + lost,
          labels: listed.map(\.label))

        switch await unsavedConfirmer(question, window) {
        case .save: return .save
        case .discard: return .discard
        case .cancel: return .cancel
        }
      })
  }

  /// What Stop Saving costs at a close that takes the window with it.
  private static let windowWaitDetail =
    "Close and Stop Saving stops each write before it replaces its file. The edits to a stopped "
    + "file are lost, since a closed window keeps nothing to reopen."

  /// Waits for every pane's saves and asks about their unsaved work before the window closes, then
  /// about what is running. The window stays usable while that last question is up, so the work is
  /// settled once more after it.
  private func askThenCloseWindow() {
    guard pendingGuard == nil else { return }

    let settlement = settlement(
      for: { [weak self] in self?.paneArea.applets ?? [] },
      title: "Save changes before closing this window?",
      waitDetail: { Self.windowWaitDetail },
      stoppedEditsAreLost: { true })

    // With nothing to settle first, the question names what runs at the moment of the close. A pane
    // whose applet exits right after is still asked about.
    let runningAtClose = hasWorkToSettle ? nil : runningTabLabels

    pendingGuard = Task { @MainActor [weak self] in
      var mayClose = await settlement.run()

      guard let self else { return }

      let labels = runningAtClose ?? runningTabLabels

      if mayClose, !labels.isEmpty {
        let request = CloseConfirmation(
          title: "Close this window?",
          detail: "Closing the window ends everything that is running in it.", labels: labels,
          confirmTitle: "Close Window", cancelTitle: "Cancel")

        mayClose = await confirmer(request, window)

        if mayClose { mayClose = await settlement.run() }
      }

      pendingGuard = nil

      if mayClose { window?.close() }
    }
  }

  private func askBeforeClosing(_ pane: NodeID, applet: any Applet) {
    let request = CloseConfirmation(
      title: "Close this pane?",
      detail:
        "Closing this pane ends what is running in it. Reopening the pane puts it back in the same place, but not the running session.",
      labels: applet.runningLabels, confirmTitle: "Close Pane", cancelTitle: "Cancel")

    ask(request) { [weak self] in
      guard let self, paneArea.applet(for: pane) === applet else { return }

      if paneArea.paneCount > 1 {
        describeAndClose(pane)
      } else {
        window?.close()
      }
    }
  }

  /// Ends the pane's applet at once and puts its description on the undo stack.
  private func describeAndClose(_ pane: NodeID) {
    guard let applet = paneArea.applet(for: pane), let removed = try? paneArea.remove(pane)
    else { return }

    let description = applet.describe()

    let closed = ClosedPane(
      stamp: issueCloseStamp(), placement: removed.placement, description: description,
      title: applet.title, preparation: ClosePreparation.start(description, restorers: restorers),
      exec: execAttachments[pane]?.declaration, control: savedControl(of: pane),
      kept: (applet as? StandInApplet).map { KeptNode(bytes: $0.keptBytes, kind: $0.keptKind) })

    started.remove(ObjectIdentifier(applet))
    exitedApplets.remove(ObjectIdentifier(applet))
    applet.paneWillClose()
    execPaneClosed(pane)
    askerPaneClosed(pane)
    applet.close()
    paneControls.forget(pane)
    placeIdentities.forget(pane: pane, in: scriptWindowID)
    sessionTabs = sessionTabs.filter { $0.value.pane != pane }
    statusCenter.paneClosed(id: pane.rawValue)
    refreshControlMarks()

    if let next = removed.refocus {
      paneArea.focus(next, keyboard: !isPaletteVisible)
    }

    ledger.push(closed)
  }

  /// Closes a launcher's pane. A launcher holds nothing to reopen.
  private func discard(_ pane: NodeID) {
    guard let applet = paneArea.applet(for: pane), let removed = try? paneArea.remove(pane)
    else { return }

    started.remove(ObjectIdentifier(applet))
    exitedApplets.remove(ObjectIdentifier(applet))
    applet.paneWillClose()
    execPaneClosed(pane)
    askerPaneClosed(pane)
    applet.close()
    paneControls.forget(pane)
    placeIdentities.forget(pane: pane, in: scriptWindowID)
    sessionTabs = sessionTabs.filter { $0.value.pane != pane }
    statusCenter.paneClosed(id: pane.rawValue)
    refreshControlMarks()

    if let next = removed.refocus {
      paneArea.focus(next, keyboard: !isPaletteVisible)
    }
  }

  /// What is running in this window. Closing the window or quitting ends all of it.
  public var runningTabLabels: [String] {
    paneArea.applets.flatMap { $0.runningLabels }
  }

  /// The last pane closes the window. When something is running in it, the user is asked first,
  /// and Cancel keeps the window. A pane whose applet ended while the question is open is not
  /// asked about again. It stays after a Cancel, and closing it then needs no question.
  private func closeLastPane() {
    guard pendingGuard == nil else { return }

    guard hasWorkToSettle || !runningTabLabels.isEmpty else {
      window?.close()
      return
    }

    askThenCloseWindow()
  }

  /// Shows a question and runs `onConfirm` when the user agrees. Declining does nothing. A second
  /// question is dropped while the first is open.
  private func ask(_ request: CloseConfirmation, onConfirm: @escaping @MainActor () -> Void) {
    guard pendingGuard == nil else { return }

    pendingGuard = Task { @MainActor [weak self] in
      guard let self else { return }

      let confirmed = await confirmer(request, window)
      pendingGuard = nil

      if confirmed {
        onConfirm()
      }
    }
  }

  /// Opens a pane from a closed pane's description, in the same place with the same kind of applet.
  /// The pane gets a new ID, and the applet starts fresh. A description this build cannot restore
  /// opens as a placeholder, which keeps its bytes.
  ///
  /// The fit is checked before the entry's preparation is waited for. A pane that does not fit
  /// keeps its entry and its preparation, and builds nothing. So does an entry whose insert fails.
  /// Only the reopened pane's own entry leaves the ledger.
  ///
  /// The step ran off the main thread when the pane closed. A reopen typed before it ends blocks
  /// here until it does.
  ///
  /// The pane gets back the control it closed with.
  private func reopenPane(_ closed: ClosedPane) -> Bool {
    guard paneArea.canInsert(at: closed.placement) else { return false }

    let restored: (applet: any Applet, isPlaceholder: Bool)

    if let kept = closed.kept {
      restored = (StandInApplet(keeping: kept.bytes, kind: kept.kind), true)
    } else {
      restored = PaneRestoration.applet(
        for: closed.description, prepared: closed.preparation.wait(), restorers: restorers)
    }

    let applet = restored.applet

    adopt(applet)

    let id: NodeID
    do {
      id = try paneArea.insert(applet, at: closed.placement)
    } catch {
      applet.close()
      return false
    }

    ledger.remove(stamp: closed.stamp)

    if let exec = closed.exec { try? declareExecDriver(exec, for: id, restored: true) }

    if let control = closed.control { carry(control, to: id) }

    startPendingApplets()
    paneArea.focus(id)

    if restored.isPlaceholder {
      statusCenter.post(
        level: .warning,
        text:
          "The pane \u{201C}\(closed.title)\u{201D} could not be restored. It is kept as it was.")
    }

    return true
  }

  // MARK: Reopening

  /// One close the window can undo: a pane in the ledger, or a tab an applet holds.
  private enum Close {
    case pane(ClosedPane)
    case tab(pane: NodeID, applet: any Applet, stamp: UInt64)

    var stamp: UInt64 {
      switch self {
      case .pane(let closed): return closed.stamp
      case .tab(_, _, let stamp): return stamp
      }
    }
  }

  /// Every close in the window, newest first. The applets keep their own tab lists, so the window
  /// asks them each time and holds no copy.
  private func closes() -> [Close] {
    var all = ledger.entries.map(Close.pane)

    for pane in paneArea.tree.paneIDs {
      guard let applet = paneArea.applet(for: pane) else { continue }

      all += applet.closedTabStamps.map { Close.tab(pane: pane, applet: applet, stamp: $0) }
    }

    return all.sorted { $0.stamp > $1.stamp }
  }

  /// True when Reopen Closed has something to try.
  var hasReopenableClose: Bool {
    !ledger.entries.isEmpty
      || paneArea.applets.contains { !$0.closedTabStamps.isEmpty }
  }

  /// How long a reopen waits for its folder before the status bar says it waits. Tests replace
  /// it, so no test sleeps.
  var reopenGrace: @MainActor () async -> Void = {
    try? await Task.sleep(for: .milliseconds(500))
  }

  /// The reopen the Reopen Closed command started, while it runs. A test waits on it.
  private(set) var reopening: Task<Void, Never>?

  /// The folder lookups of the reopens that wait, by pane and close.
  var reopenChecks: [NodeID: [UInt64: Task<DirectoryStart, Never>]] = [:]

  /// The screenshot saves whose folder is being looked up.
  var screenshotLookups: [UUID: Task<Void, Never>] = [:]

  /// Starts a reopen from the command. The folder checks of a tab's reopen run off the main thread,
  /// so the command returns at once.
  func startReopenClosed() {
    reopening = Task { @MainActor [weak self] in
      await self?.reopenClosed()
    }
  }

  /// Reopens the newest close in the window, a tab or a pane. It walks the closes newest first and
  /// stops at the first that comes back. A close that fails keeps its entry and its place, and the
  /// walk goes on to the next older one. One message says what failed, why, what to do, and what
  /// reopened instead.
  ///
  /// A tab's folder is checked off the main thread before the tab reopens, and the entry leaves the
  /// reopen list while the check waits. On a folder that does not answer within a moment, the
  /// status bar says the reopen waits. When the check answers, the walk collects the closes again
  /// and checks that the pane and the window still allow the reopen. The reopened tab takes the
  /// selection and the focus only when the focus has not moved since the press.
  func reopenClosed() async {
    guard paneActionsEnabled else { return }

    let focusAtPress = paneArea.focusedPane
    var failures: [String] = []
    var lastTried = UInt64.max

    while let close = closes().first(where: { $0.stamp < lastTried }) {
      lastTried = close.stamp

      switch close {
      case .tab(let pane, let applet, let stamp):
        let result: TabReopenResult
        let focusUnmoved: Bool
        var unchecked: String?

        switch applet.beginReopen(stamp: stamp) {
        case .missing:
          continue

        case .noDirectory:
          result = applet.reopenTab(stamp: stamp, startingIn: .none, select: true)
          focusUnmoved = true

        case .directory(let title, let hint):
          let found = await resolveForReopen(hint, title: title, stamp: stamp, in: pane)

          guard paneActionsEnabled, stands(pane: pane),
            paneArea.applet(for: pane) === applet
          else {
            applet.endReopen(stamp: stamp)
            postReopenFailures(failures, reopened: nil)
            return
          }

          focusUnmoved = paneArea.focusedPane == focusAtPress

          let folder: ReopenFolder

          switch found {
          case .start(let resolved):
            folder = .resolved(resolved)
          case .unchecked(let path, let reason):
            folder = .unchecked(hint, path: path, reason: reason)
            unchecked = reason
          }

          result = applet.reopenTab(stamp: stamp, startingIn: folder, select: focusUnmoved)
        }

        switch result {
        case .reopened(let title):
          if focusUnmoved { paneArea.focus(pane) }

          postReopenFailures(failures, reopened: "tab \u{201C}\(title)\u{201D}")

          if let unchecked {
            let shown = StatusText.bounded(title, maximumBytes: 80)

            statusCenter.post(
              level: .warning,
              text:
                "The folder of the tab \u{201C}\(shown)\u{201D} could not be checked. \(unchecked)")
          }

          return

        case .missing:
          continue

        case .failed(let title, let reason):
          let ended = reason.hasSuffix(".") ? reason : reason + "."
          failures.append("The tab \u{201C}\(title)\u{201D} could not be reopened: \(ended)")
        }

      case .pane(let closed):
        if reopenPane(closed) {
          postReopenFailures(failures, reopened: "pane \u{201C}\(closed.title)\u{201D}")
          return
        }

        failures.append(
          "The pane \u{201C}\(closed.title)\u{201D} does not fit in the window. "
            + "Make the window larger, then try again.")
      }
    }

    if failures.isEmpty {
      statusCenter.post(
        level: .info, text: "There is no closed tab or pane to reopen.")
    } else {
      postReopenFailures(failures, reopened: nil)
    }
  }

  /// Looks a closed tab's folder up. When the answer takes longer than the grace, the status bar
  /// says the reopen waits for the folder. The pane's close, or the window's, withdraws the lookup.
  private func resolveForReopen(
    _ hint: DirectoryHint, title: String, stamp: UInt64, in pane: NodeID
  ) async -> DirectoryStart {
    let notice = Task { @MainActor [weak self, reopenGrace] in
      await reopenGrace()

      guard !Task.isCancelled else { return }

      let shown = StatusText.bounded(title, maximumBytes: 80)

      self?.statusCenter.post(
        level: .info, text: "Reopening the tab \u{201C}\(shown)\u{201D} waits for its folder.")
    }

    let directories = self.directories
    let check = Task { await directories.resolve(hint, as: .terminal) }

    reopenChecks[pane, default: [:]][stamp] = check

    let found = await check.value

    reopenChecks[pane]?[stamp] = nil
    notice.cancel()

    return found
  }

  private func postReopenFailures(_ failures: [String], reopened: String?) {
    guard !failures.isEmpty else { return }

    let outcome = reopened.map { "Reopened the \($0) instead." } ?? "Nothing was reopened."

    statusCenter.post(
      level: .warning, text: (failures + [outcome]).joined(separator: " "))
  }

  // MARK: Saved layout

  /// The window as a saved layout holds it. The undo stack is not part of it. The IDs of closed
  /// panes stay below the layout's high-water mark.
  ///
  /// A pane with no applet cannot happen while the window is consistent. If it did, the pane is
  /// left out, so the rest of the layout still saves. A window with no pane left is not saved.
  func savedWindow() -> SavedWindow? {
    guard let window else { return nil }

    var marks: [NodeID: SavedMark] = [:]

    guard let tree = savedNode(paneArea.tree.root, marks: &marks) else { return nil }

    savedMarks = marks

    return SavedWindow(
      frame: restingFrame, screen: window.screen?.frame, tree: tree,
      focusedPane: savedFocus(), highWaterMark: paneArea.tree.highWaterMark)
  }

  /// The focus a save writes. A stand-in's own ID is not in its bytes, so focus on one writes the
  /// focus the file named inside it, or none. A save with no change then keeps the file's focus.
  private func savedFocus() -> NodeID? {
    let focused = paneArea.focusedPane

    guard paneArea.applet(for: focused) is StandInApplet else { return focused }

    return keptFocus[focused]
  }

  /// Tells each applet in the window that the app is quitting and the layout is saved next.
  func prepareLayoutForQuit() {
    for applet in paneArea.applets { applet.willQuit() }
  }

  /// A pane saves the control it has as intent, or the intent it was restored with while the user
  /// has not changed it. A group saves its structure with no owner.
  private func savedNode(_ node: Node, marks: inout [NodeID: SavedMark]) -> SavedNode? {
    switch node {
    case .pane(let pane):
      guard let applet = paneArea.applet(for: pane.id) else { return nil }

      // A stand-in writes its node's bytes in the pane's slot, never a pane around them.
      if let standIn = applet as? StandInApplet {
        marks[pane.id] = SavedMark(applet: applet, revision: nil, description: applet.describe())
        return .kept(KeptNode(bytes: standIn.keptBytes))
      }

      // The revision is read before the description. A change that lands between the two reads
      // then leaves the mark behind the description, so the next report saves again.
      let revision = applet.savedStateRevision
      let description = applet.savedDescription()

      marks[pane.id] = SavedMark(
        applet: applet, revision: revision, description: revision == nil ? description : nil)

      return .pane(id: pane.id, applet: description, control: savedControl(of: pane.id))

    case .group(let group):
      guard let inner = savedNode(group.content, marks: &marks) else { return nil }

      let members = group.members.filter { inner.paneIDs.contains($0) }

      guard !members.isEmpty else { return inner }

      return .group(
        id: group.id, source: group.source, members: Array(members),
        record: groupRecords.saved(of: group.id), node: inner)

    case .split(let split):
      var children: [SavedChild] = []

      for child in split.children {
        if let saved = savedNode(child.node, marks: &marks) {
          children.append(SavedChild(node: saved, weight: child.weight))
        }
      }

      switch children.count {
      case 0: return nil
      case 1: return children[0].node
      default: return .split(id: split.id, axis: split.axis, children: children)
      }
    }
  }

  /// A title or segment change that leaves the saved state the same, such as a spinner in a title,
  /// is not a layout change.
  ///
  /// An applet with a saved-state revision is checked by that revision against the one recorded at
  /// the last save, and the check builds no description. Any other applet is checked by comparing
  /// its saved description with the recorded one. The undo-only part never counts, since a layout
  /// file does not hold it. A pane with no mark counts as changed, and costs no applet call.
  private func notifyLayoutIfDescriptionChanged(_ applet: any Applet) {
    guard let pane = paneArea.paneID(for: applet), let mark = savedMarks[pane] else {
      onLayoutChange?()
      return
    }

    if let revision = applet.savedStateRevision {
      if mark.applet !== applet || mark.revision != revision { onLayoutChange?() }
      return
    }

    guard let saved = mark.description, saved == applet.savedDescription() else {
      onLayoutChange?()
      return
    }
  }

  // MARK: Window

  /// The red button and Cmd-Q on the last window end here. When a save is under way in the window,
  /// the sheet waits for it. When a pane holds unsaved work, or something is running, the sheet asks.
  /// The close waits for each answer, and looks at the unsaved work again after the last one.
  public func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard hasWorkToSettle || !runningTabLabels.isEmpty else { return true }

    askThenCloseWindow()
    return false
  }

  public func windowDidMove(_ notification: Notification) {
    onLayoutChange?()
  }

  public func windowDidResize(_ notification: Notification) {
    onLayoutChange?()
  }

  /// Closing the window ends every applet in it and lets go of the undo stack. Undoing a closed
  /// window is out of scope.
  public func windowWillClose(_ notification: Notification) {
    guard !panesClosed else { return }

    panesClosed = true
    closeLifetime.end()
    endPaletteWork()
    openWaits.windowClosed()

    for applet in paneArea.applets { applet.paneWillClose() }

    for pane in paneArea.tree.paneIDs { execPaneClosed(pane) }

    for lookup in screenshotLookups.values { lookup.cancel() }

    for applet in paneArea.applets { applet.close() }

    dispatcher.failAllPending(AppletCommandError(.notFound, "the window closed"))

    ledger.removeAll()

    let handler = onClose
    onClose = nil
    handler?(self)
  }

  // MARK: Applet host

  public func issueCloseStamp() -> UInt64 {
    lastCloseStamp += 1
    return lastCloseStamp
  }

  /// A pane whose applet ended closes, and goes on the reopen list like any other close.
  public func appletDidExit(_ applet: any Applet) {
    if let pane = paneArea.paneID(for: applet) {
      exitedApplets.insert(ObjectIdentifier(applet))
      closePane(pane, appletEnded: true)
    }
  }

  /// Only the focused pane's applet shows in the bar, so a change in any other applet is not
  /// the bar's business until that pane takes focus.
  public func appletDidChange(_ applet: any Applet) {
    notifyLayoutIfDescriptionChanged(applet)
    onInspectableChange?()
    signalSaveWaits()

    if applet is any ControllerSuspending { refreshControlMarks() }

    refreshKeyIndicator()

    guard applet === paneArea.applet(for: paneArea.focusedPane) else { return }

    refreshStatusBar()
  }

  /// Where a pane's tab reports go once they are read back, besides the palette's index. A test sets
  /// it to see what the window read.
  var paneTabUpdateSink: (@MainActor (NodeID, PaneTabUpdate) -> Void)?

  /// Records the tab as recent when it is the focused pane's. A tab that changes in the
  /// background never counts as recent. Then the palette updates its rows in place, a moment later.
  ///
  /// The work follows the change. A report that names nothing returns at once. A reported remove
  /// drops the removed tabs' identities by ID, and the whole-list form prunes only this pane's.
  public func appletTabsDidChange(_ applet: any Applet, change: AppletTabChange) {
    guard !change.isNone else { return }

    if let pane = paneArea.paneID(for: applet) {
      let tabs = applet.publishedTabs

      if change.isWholeList {
        placeIdentities.forgetTabs(in: pane, of: scriptWindowID, keeping: { tabs.contains($0) })
      } else if !change.removed.isEmpty {
        placeIdentities.forget(
          tabs: change.removed.filter { !tabs.contains($0) }, in: pane, of: scriptWindowID)
      }

      feedPaletteIndex(of: applet, in: pane, change: change)
    }

    refreshPaneMarkers(of: applet)
    onInspectableChange?()

    if applet === paneArea.applet(for: paneArea.focusedPane) {
      recordFocusedTab()
    }

    schedulePaletteRefresh()
  }

  /// The question names what asked: the subject the applet gives, such as a background tab, or
  /// else the applet's title.
  public func applet(
    _ applet: any Applet, confirm request: AppletConfirmation, lifetime: LinkLifetime? = nil
  ) async -> Bool {
    let name = request.subject ?? applet.title
    let detail =
      request.namesItsAsker ? request.detail : "Pane \u{201C}\(name)\u{201D}. \(request.detail)"

    let question = CloseConfirmation(
      title: request.title, detail: detail,
      confirmTitle: request.confirmTitle, cancelTitle: request.cancelTitle)

    guard let lifetime else { return await confirmer(question, window) }

    guard await lifetimeQuestions.acquire(lifetime: lifetime) else { return false }

    defer { lifetimeQuestions.release() }

    return await endingConfirmer(question, window, lifetime)
  }

  /// Asks Save, Don't Save, or Cancel for the unsaved work of the tabs an applet is about to close.
  /// The question waits its turn behind the window's other questions that carry a lifetime.
  public func applet(
    _ applet: any Applet, askUnsaved question: AppletUnsavedQuestion, lifetime: LinkLifetime
  ) async -> AppletUnsavedAnswer {
    guard await lifetimeQuestions.acquire(lifetime: lifetime) else { return .cancel }

    defer { lifetimeQuestions.release() }

    let asked = UnsavedQuestion(
      title: question.title, detail: question.detail, labels: question.labels)

    switch await endingUnsavedConfirmer(asked, window, lifetime) {
    case .save: return .save
    case .discard: return .discard
    case .cancel: return .cancel
    }
  }

  public func applet(
    _ applet: any Applet, askPermission request: AppletPermissionRequest,
    lifetime: LinkLifetime? = nil
  ) async -> AppletPermissionAnswer {
    if lifetime?.hasEnded == true { return .deny }

    let name = request.subject ?? applet.title

    var named = request
    named.detail = "Pane \u{201C}\(name)\u{201D}. \(request.detail)"

    guard let pane = paneArea.paneID(for: applet) else { return .deny }

    let requester = PermissionRequests.Requester.terminal(
      window: scriptWindowID, pane: pane.rawValue)

    lastPermissionScope += 1

    let key = PermissionRequests.Key(
      requester: requester, power: named.scope ?? "question \(lastPermissionScope)")

    let handler = lifetime?.onEnd { [permissionRequests] in permissionRequests.end(key: key) }

    defer { lifetime?.removeHandler(handler) }

    return await withCheckedContinuation { continuation in
      let outcome = permissionRequests.ask(
        key, subject: "Programs in \u{201C}\(name)\u{201D}", title: named.title,
        detail: named.detail, sessionTitle: named.sessionTitle
      ) { answer in
        switch answer {
        case .allowOnce: continuation.resume(returning: .allowOnce)
        case .allowForSession: continuation.resume(returning: .allowForSession)
        case .deny, .withdrawn: continuation.resume(returning: .deny)
        }
      }

      if outcome != .waiting { continuation.resume(returning: .deny) }
    }
  }

  func applet(
    _ applet: any Applet, in pane: NodeID, sessionStarted tab: AppletTabID, pid: pid_t,
    started: Int, generation: UInt64
  ) {
    sessionTabs[ProcessIdentity(pid: pid, started: started)] = (pane, tab, generation)
    onSessionStarted?(scriptWindowID, pane, tab, pid, started, generation)
  }

  func applet(
    _ applet: any Applet, in pane: NodeID, sessionEnded tab: AppletTabID, pid: pid_t, started: Int
  ) {
    sessionTabs[ProcessIdentity(pid: pid, started: started)] = nil
    onSessionEnded?(scriptWindowID, pane, tab, pid, started)
  }

  /// Shows or clears the pane's banner: a file the user chose that did not load, a refused drop, or
  /// a page dialog uniterm dismissed. A notice from an applet that no longer holds the pane is
  /// ignored, so a closed applet cannot draw on its successor.
  func applet(_ applet: any Applet, in pane: NodeID, loadFailure notice: LoadFailureNotice?) {
    guard paneArea.applet(for: pane) === applet else { return }

    paneArea.paneView(for: pane)?.loadFailure = notice
  }

  /// The banner a pane shows, or nil when none shows. Tests read it.
  func loadFailure(of pane: NodeID) -> LoadFailureNotice? {
    paneArea.paneView(for: pane)?.loadFailure
  }

  /// Runs the pane's own Open in This Pane for the banner's Choose Another button.
  func chooseAnotherFile(in pane: NodeID) {
    guard let applet = paneArea.applet(for: pane) as? any SourceReplacing else { return }

    Task { @MainActor in
      await SourceOpening.open(applet, picker: applet.openPicker)
    }
  }
}
