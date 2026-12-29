import AppKit
import AppletKit
import ChildGuardWire
import DirectoryResolution
import Foundation
import LayoutKit
import PaneModel
import ScriptHost
import SourceAccess
import StatusKit

/// Where a new window lands when it cascades from an existing one.
enum WindowCascade {
  /// How far each cascaded window moves right and down.
  static let step: CGFloat = 28

  /// The top-left corner for a window of `size` that follows `anchor`. The window moves one step
  /// right and down. When that would push it past the right or bottom edge of `visible`, it wraps
  /// to the top-left corner of `visible`. Without a visible frame there is no edge to hit.
  static func topLeft(after anchor: NSRect, size: NSSize, in visible: NSRect?) -> NSPoint {
    let x = anchor.minX + step
    let y = anchor.maxY - step

    guard let visible else { return NSPoint(x: x, y: y) }

    if x + size.width <= visible.maxX, y - size.height >= visible.minY {
      return NSPoint(x: x, y: y)
    }

    return NSPoint(x: visible.minX, y: visible.maxY)
  }
}

/// The part of a window that bringing it forward touches. A test replaces the window with a fake
/// that reports itself minimized.
@MainActor
protocol ForwardableWindow {
  var isMiniaturized: Bool { get }

  func deminiaturize(_ sender: Any?)
  func makeKeyAndOrderFront(_ sender: Any?)
}

extension NSWindow: ForwardableWindow {}

public enum WindowSetError: Error, Equatable, LocalizedError {
  case cannotRoute
  case cannotPopOut

  public var errorDescription: String? {
    switch self {
    case .cannotPopOut: return "This build cannot open a window for the pane."
    case .cannotRoute: return nil
    }
  }
}

/// The open main windows, in the order they were opened.
///
/// Each window has its own controller, so its own pane tree, status bar, and status center. The
/// set creates a window, cascades it from the active one, and lets go of its controller when the
/// window closes. Closing the last window leaves the set empty and ends nothing.
@MainActor
public final class WindowSet {
  /// Makes the controller for one window. The identifier names the window to accessibility. The
  /// directory is where the window's first pane starts, taken from the active window's focused
  /// pane. It is nil when there is no active window or its pane reports none.
  public typealias Factory =
    @MainActor (_ identifier: String, _ directory: StartDirectory?) throws -> MainWindowController

  /// What every program may take from the user, by source, for the whole app. A source that acts
  /// in two windows spends one budget for each kind, and a relaunch starts every budget full.
  public let programBudgets = ProgramBudgets()

  /// What every window counts a grant's results in, so one program's results together stay under
  /// one run cap however many windows it works in.
  public let resultBudget = ResultBudget()

  private var lastDriverOwner: UInt64 = 0

  /// Tells observers that something the Pane Inspector shows may have changed, in any window: a
  /// focus move, a title or segment change, a tab change, a control change, a window becoming key,
  /// a window closing, or an adoption request filed or answered.
  ///
  /// It fires in the middle of the change, so an observer marks itself dirty and reads once the
  /// turn ends. It carries no payload, since the reader asks for what it shows.
  public let paneChanges = ChangeObservers()

  private var adoptionToken: ChangeObservers.Token?

  /// The open windows' controllers, oldest first. A window leaves the list the moment it closes.
  public private(set) var controllers: [MainWindowController] = []

  /// The windows of the saved layout that this build cannot read, oldest first. They are not main
  /// windows. No program lists them, and no pane moves into them.
  public private(set) var keptWindows: [KeptWindowController] = []

  /// Kept windows that closed in this turn, held until it ends.
  private var closingKept: [KeptWindowController] = []

  /// The number of the last kept window opened. Kept windows count apart from main windows, so a
  /// kept window never takes a main window's name.
  private var keptSerial = 0

  /// Every open window a save writes, main and kept, in the order they opened.
  private var layoutOrder: [ObjectIdentifier] = []

  /// The members of the layout file's top level that this build does not know. A save writes them
  /// back as read.
  public var keptMembers: [KeptMember] = []

  /// Makes the controller for a window of a saved layout. The controller restores its panes from
  /// the saved window. It cannot fail, since the reader is the one check of whether this build can
  /// use a window.
  public typealias RestoringFactory =
    @MainActor (_ identifier: String, _ restored: RestoredWindow) -> MainWindowController

  /// Makes the controller for a window that holds one routed pane. The pane is the window's only
  /// pane. No shell starts beside it, and no directory comes from another window.
  public typealias RoutedFactory =
    @MainActor (_ identifier: String, _ applet: any Applet) throws -> MainWindowController

  /// Makes a fresh window around an already running pane, preserving its ID.
  public typealias PoppedFactory =
    @MainActor (_ identifier: String, _ pane: NodeID, _ applet: any Applet) throws
    -> MainWindowController

  private let makePoppedController: PoppedFactory?
  var canPopOutPane: Bool { makePoppedController != nil }

  public typealias PreparedFactory =
    @MainActor (_ identifier: String, _ panes: PreparedWindowPanes) throws -> MainWindowController

  private let makePreparedController: PreparedFactory?

  /// The one window each program run has opened, keyed by the run's connection. An entry names the
  /// window the run acts from and the window it opened. It outlives the opened window and marks the
  /// run's one window as used, so a run cannot open a second after the user closes the first.
  /// `controllerEnded` clears it.
  var presenterWindows: [UInt64: (source: UInt64, opened: UInt64)] = [:]
  var presenterDisplays: @MainActor () -> PresenterDisplays = PresenterDisplays.attached

  /// Makes a presenter see one display, whatever the host has attached. A UI test asks for it, so a
  /// presenter run never moves a window onto a screen the developer is working on.
  public func presentOnOneDisplay() {
    let only = NSRect(x: 0, y: 0, width: 1440, height: 900)

    presenterDisplays = { PresenterDisplays(frames: [only], mirrored: false, separateSpaces: true) }
  }

  private let makeController: Factory
  private let makeRestoredController: RestoringFactory?
  private let makeRoutedController: RoutedFactory?
  private let visibleFrame: @MainActor (NSWindow) -> NSRect?
  private let screens: @MainActor () -> [ScreenArea]
  private var serial = 0
  private var windowIDs: WindowIDSource

  /// Messages posted while no window was open, oldest first.
  private var held: [(level: StatusLevel, text: String)] = []

  /// The bound of each kind of program-driven line, and the clock they read. A test replaces it.
  private var programLines: [ProgramLineKind: ProgramLineBound] = [:]
  var lineClock: @MainActor () -> TimeInterval = { SystemStatusClock().now }

  /// What the held list gave up to stay within its limit, and the most severe level among it.
  private var heldDropped = 0
  private var heldDroppedLevel = StatusLevel.info

  /// Controllers whose windows have closed. The window that is closing still calls into its
  /// controller, so the set keeps it alive until the next turn of the main actor.
  private var closing: [MainWindowController] = []

  private let confirmer: CloseConfirmer
  private let unsavedConfirmer: UnsavedConfirmer

  /// Runs when a window opens or closes, and when anything a saved layout holds changes in one.
  public var onLayoutChange: (() -> Void)?

  /// Runs when a terminal or REPL session starts, with the window's script ID, the pane, the tab,
  /// the spawned process and its start time, and the session generation.
  private var onSessionStarted: ((UInt64, NodeID, AppletTabID, pid_t, Int, UInt64) -> Void)?

  /// Runs when a session ends, with the window's script ID, the pane, the tab, and the process.
  private var onSessionEnded: ((UInt64, NodeID, AppletTabID, pid_t, Int) -> Void)?

  /// Runs after a window closed, with its script ID. Every session in it has ended by then.
  private var onScriptWindowClosed: ((UInt64) -> Void)?

  /// Runs after a pane moved into a window of its own, with the script ID of the window it left,
  /// the pane, and the script ID of the window that holds it now.
  private var onPaneMoved: ((UInt64, NodeID, UInt64) -> Void)?

  /// The states that belong to the window rather than to a pane, as the instance sees them.
  /// Every window shows them, including one that opens later. They live here, above any one
  /// window, and the set never writes them to the layout file.
  public private(set) var windowStates = WindowStates()

  /// Marks `kind` as holding in every window of the instance, and in each window that opens
  /// later. A `label` shows beside the slot's icon.
  public func setWindowState(_ kind: WindowStateKind, text: String, label: String? = nil) {
    windowStates.set(kind, text: text, label: label)
    publishWindowStates()
  }

  /// Ends `kind` in every window.
  public func clearWindowState(_ kind: WindowStateKind) {
    windowStates.clear(kind)
    publishWindowStates()
  }

  /// Sends each window's session starts and ends, each window close, and each pane that moves to
  /// another window, to the given handlers. The app wires them to the script host once it has one.
  public func wireSessionReporting(
    onStarted: @escaping (UInt64, NodeID, AppletTabID, pid_t, Int, UInt64) -> Void,
    onEnded: @escaping (UInt64, NodeID, AppletTabID, pid_t, Int) -> Void,
    onWindowClosed: @escaping (UInt64) -> Void,
    onPaneMoved: @escaping (UInt64, NodeID, UInt64) -> Void
  ) {
    onSessionStarted = onStarted
    onSessionEnded = onEnded
    onScriptWindowClosed = onWindowClosed
    self.onPaneMoved = onPaneMoved
  }

  private func publishWindowStates() {
    for controller in controllers {
      controller.windowStates = windowStates
    }
  }

  /// The visible frame decides where a cascade wraps. It defaults to the window's screen. The
  /// confirmer asks before a quit that would end something running.
  ///
  /// The screens place a restored window. They default to the screens attached now, the main one
  /// first. A restored window comes from `makeRestoredController`, and without one a saved window
  /// cannot be opened.
  public init(
    visibleFrame: @escaping @MainActor (NSWindow) -> NSRect? = { window in
      (window.screen ?? NSScreen.main)?.visibleFrame
    },
    screens: @escaping @MainActor () -> [ScreenArea] = WindowSet.attachedScreens,
    confirmer: @escaping CloseConfirmer = CloseDialog.present,
    unsavedConfirmer: @escaping UnsavedConfirmer = UnsavedDialog.present,
    makeRestoredController: RestoringFactory? = nil,
    makeRoutedController: RoutedFactory? = nil,
    makePreparedController: PreparedFactory? = nil,
    makePoppedController: PoppedFactory? = nil,
    windowIDs: WindowIDSource = WindowIDSource(),
    makeController: @escaping Factory
  ) {
    self.windowIDs = windowIDs
    self.visibleFrame = visibleFrame
    self.screens = screens
    self.confirmer = confirmer
    self.unsavedConfirmer = unsavedConfirmer
    self.makeRestoredController = makeRestoredController
    self.makeRoutedController = makeRoutedController
    self.makePreparedController = makePreparedController
    self.makePoppedController = makePoppedController
    self.makeController = makeController

    adoptionToken = adoptionRequests.changes.add { [weak self] in self?.paneChanges.notify() }
  }

  /// The screens attached now. The first is the main screen.
  public static let attachedScreens: @MainActor () -> [ScreenArea] = {
    NSScreen.screens.map { ScreenArea(frame: $0.frame, visibleFrame: $0.visibleFrame) }
  }

  /// Everything running in any window. Quitting ends all of it.
  public var runningTabLabels: [String] {
    controllers.flatMap { $0.runningTabLabels }
  }

  /// Asks before a quit that would lose unsaved work or end something running. It waits for every
  /// save under way first. Unsaved work comes next, and Save saves each pane in window order.
  /// Returns true when the app may quit.
  public func shouldQuit() async -> Bool {
    let settlement = UnsavedSettlement(
      parties: { [self] in
        controllers.flatMap { $0.paneArea.applets.map { UnsavedParty($0) } }
      },
      waitDetail: {
        "Quit and Stop Saving stops each write before it replaces its file. The edits to a stopped "
          + "file are lost."
      },
      stopTitle: "Quit and Stop Saving", lifetime: LinkLifetime(),
      awaitSaves: { [self] wait, lifetime in
        guard let asking = activeController else { return .cancel }

        // A save started or ended in any window changes what this window's wait has to say.
        let observer = paneChanges.add { [weak asking] in asking?.signalSaveWaits() }

        defer { withExtendedLifetime(observer) {} }

        return await asking.awaitSaves(wait, lifetime: lifetime)
      },
      ask: { [self] listed, stopped in
        let question = UnsavedQuestion(
          title: "Save changes before quitting?",
          detail: "Your changes are lost if you don\u{2019}t save them."
            + UnsavedQuestion.lostEdits(of: stopped),
          labels: listed.map(\.label))

        switch await unsavedConfirmer(question, activeController?.window) {
        case .save: return .save
        case .discard: return .discard
        case .cancel: return .cancel
        }
      })

    guard await settlement.run() else { return false }

    let labels = runningTabLabels

    guard !labels.isEmpty else { return true }

    let request = CloseConfirmation(
      title: "Quit uniterm?",
      detail: "Quitting ends everything that is running in every window.", labels: labels,
      confirmTitle: "Quit", cancelTitle: "Cancel")

    guard await confirmer(request, activeController?.window) else { return false }

    // Another window stayed usable while the question was up, so a save or an edit may have come.
    return await settlement.run()
  }

  /// The identifier of the nth window ever opened. The first keeps the plain name. A number is
  /// never reused, so two open windows never share an identifier.
  static func identifier(forSerial serial: Int) -> String {
    serial == 1 ? "main-window" : "main-window-\(serial)"
  }

  /// The frame a new window is placed from, without the room `window` grew for its banner.
  private func restingFrame(of window: NSWindow) -> NSRect {
    controllers.first { $0.window === window }?.restingFrame ?? window.frame
  }

  /// The window that menu actions and new windows follow: the key window, else the main one, else
  /// the one opened last.
  public var activeController: MainWindowController? {
    controllers.last { $0.window?.isKeyWindow == true }
      ?? controllers.last { $0.window?.isMainWindow == true }
      ?? controllers.last
  }

  /// The open windows that have been key, least recently key first. It survives the app going to
  /// the background, since no window is key then.
  private var keyOrder: [MainWindowController] = []

  /// The controller whose window was key most recently, among the windows still open.
  public var mostRecentlyKey: MainWindowController? { keyOrder.last }

  /// The controller a Launch Services open anchors to: the window that was key last, else the
  /// newest window.
  public var launchAnchorController: MainWindowController? {
    mostRecentlyKey ?? controllers.last
  }

  /// Records that a window became key.
  func noteKey(_ controller: MainWindowController) {
    guard controllers.contains(where: { $0 === controller }) else { return }

    keyOrder.removeAll { $0 === controller }
    keyOrder.append(controller)
    paneChanges.notify()
  }

  /// The focused pane of the window that was key last. Nil when no window is open.
  public func launchAnchor() -> RouteAnchor? {
    guard let controller = launchAnchorController else { return nil }

    return RouteAnchor(controller: controller, pane: controller.focusedPane)
  }

  /// Brings a window forward, unminimized, and activates the app.
  public func bringForward(_ controller: MainWindowController) {
    guard let window = controller.window else { return }

    Self.bringForward(window)
    NSApp.activate()
  }

  /// Restores a minimized window, then makes it key and frontmost.
  static func bringForward(_ window: some ForwardableWindow) {
    if window.isMiniaturized {
      window.deminiaturize(nil)
    }

    window.makeKeyAndOrderFront(nil)
  }

  /// Opens a window, shows it, and returns its controller. It cascades from the active window, and
  /// the first window is centered. Its first pane starts in the directory the active window's
  /// focused pane reports. When the factory throws, nothing opens and no number is used.
  @discardableResult
  public func open() throws -> MainWindowController {
    let anchor = activeController?.window
    let directory = activeController?.focusedDirectory.map { StartDirectory.held($0) }

    let number = serial + 1
    let controller = try makeController(Self.identifier(forSerial: number), directory)
    serial = number

    register(controller)

    if let anchor, let window = controller.window {
      let corner = WindowCascade.topLeft(
        after: restingFrame(of: anchor), size: window.frame.size, in: visibleFrame(anchor))
      window.setFrameTopLeftPoint(corner)
    }

    show(controller)
    return controller
  }

  /// Opens a window whose only pane is `applet`, and returns its controller. It cascades from the
  /// active window like any new window, and it takes no directory from it. When the factory
  /// throws, nothing opens, no number is used, and the applet stays the caller's to close.
  @discardableResult
  public func open(routing applet: any Applet, makeKey: Bool = true) throws
    -> MainWindowController
  {
    guard let makeRoutedController else {
      throw WindowSetError.cannotRoute
    }

    let anchor = activeController?.window

    let number = serial + 1
    let controller = try makeRoutedController(Self.identifier(forSerial: number), applet)
    serial = number

    register(controller)

    if let anchor, let window = controller.window {
      let corner = WindowCascade.topLeft(
        after: restingFrame(of: anchor), size: window.frame.size, in: visibleFrame(anchor))
      window.setFrameTopLeftPoint(corner)
    }

    show(controller, makeKey: makeKey)
    return controller
  }

  /// Moves a live pane out of `source` into a window of its own. The pane keeps its ID, its applet,
  /// and its sessions. A source left with no pane closes. When the new window cannot be made,
  /// nothing changes and no number is used.
  ///
  /// The script host hears of the move, so the content a script sent to the pane follows it.
  func popOutPane(_ pane: NodeID, from source: MainWindowController) throws {
    guard let makePoppedController, let applet = source.paneArea.applet(for: pane) else {
      throw WindowSetError.cannotPopOut
    }

    let number = serial + 1
    let destination = try makePoppedController(Self.identifier(forSerial: number), pane, applet)
    serial = number

    register(destination)

    if let anchor = source.window, let window = destination.window {
      let corner = WindowCascade.topLeft(
        after: restingFrame(of: anchor), size: window.frame.size, in: visibleFrame(anchor))
      window.setFrameTopLeftPoint(corner)
    }

    source.releaseMovedPane(pane, applet: applet, to: destination)
    onPaneMoved?(source.scriptWindowID, pane, destination.scriptWindowID)
    show(destination)

    if source.paneArea.paneCount == 0 { source.window?.close() }
  }

  func open(presenter panes: PreparedWindowPanes, on frame: NSRect, source: UInt64)
    throws -> MainWindowController
  {
    guard let makePreparedController else { throw WindowSetError.cannotRoute }

    let number = serial + 1
    let controller = try makePreparedController(Self.identifier(forSerial: number), panes)

    if let window = controller.window {
      let screen = NSScreen.screens.first { $0.frame == frame }
      let visible = screen?.visibleFrame ?? frame
      let width = min(window.frame.width, visible.width)
      let height = min(window.frame.height, visible.height)
      let centered = NSRect(
        x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
      window.setFrame(centered, display: false)
    }

    guard controller.paneAreaHoldsItsPanes() else { throw PaneLayoutError.noRoom }

    serial = number
    register(controller)
    presenterWindows[panes.owner.id] = (source, controller.scriptWindowID)
    controller.configurePreparedPanes(panes)
    show(controller)
    return controller
  }

  /// Opens a window of a saved layout where it was, moved onto a screen that exists now. It cannot
  /// fail. A set made without `makeRestoredController` is not wired to restore, and stops here.
  @discardableResult
  public func open(restoring restored: RestoredWindow) -> MainWindowController {
    guard let makeRestoredController else {
      preconditionFailure("a window set that restores a layout needs makeRestoredController")
    }

    let number = serial + 1
    let controller = makeRestoredController(Self.identifier(forSerial: number), restored)
    serial = number

    register(controller)

    if let window = controller.window {
      let minimum = window.frameRect(
        forContentRect: NSRect(origin: .zero, size: window.contentMinSize)
      ).size

      let frame = FrameClamp.clamp(
        restored.saved.frame, savedScreen: restored.saved.screen, screens: screens(),
        minimumSize: minimum)

      window.setFrame(frame, display: false)
      controller.refreshMinimumSize()
    }

    show(controller)
    return controller
  }

  /// Opens a window of a saved layout that this build cannot read. It holds the window's bytes and
  /// nothing else, and a save writes them back in its place.
  @discardableResult
  public func open(keeping kept: KeptNode) -> KeptWindowController {
    keptSerial += 1

    let controller = KeptWindowController(keeping: kept, identifier: "kept-window-\(keptSerial)")

    if let anchor = activeController?.window ?? keptWindows.last?.window,
      let window = controller.window
    {
      let corner = WindowCascade.topLeft(
        after: restingFrame(of: anchor), size: window.frame.size, in: visibleFrame(anchor))
      window.setFrameTopLeftPoint(corner)
    }

    controller.onClose = { [weak self] closed in
      guard let self else { return }

      keptWindows.removeAll { $0 === closed }
      layoutOrder.removeAll { $0 == ObjectIdentifier(closed) }
      onLayoutChange?()

      // The close runs inside the window's own notification. The controller stays alive until
      // that turn ends, as a closing main window's does.
      closingKept.append(closed)

      Task { @MainActor [weak self] in
        self?.closingKept.removeAll { $0 === closed }
      }
    }

    keptWindows.append(controller)
    layoutOrder.append(ObjectIdentifier(controller))
    controller.showWindow(nil)
    onLayoutChange?()

    return controller
  }

  /// The identities programs name windows, panes, and tabs by, for every window. A window takes
  /// the table it finds here when it opens, so a test swaps it before opening one.
  var placeIdentities = PlaceIdentities()

  /// The open window a script's ID names. An ID from another launch, or of a window that closed,
  /// names nothing.
  func controller(forScriptWindow id: UInt64) -> MainWindowController? {
    controllers.first { $0.scriptWindowID == id }
  }

  /// Who may launch which exec driver, for every window. The Pending Requests panel lists its
  /// requests and grants, and only the panel decides them.
  public let launchAuthority = ExecLaunchAuthority()

  /// The runs that asked to adopt a restored group. The Pending Requests panel lists them, and
  /// only the panel answers them.
  public let adoptionRequests = AdoptionRequests()

  /// The permission questions of every window, its drivers, and its terminals. The script host
  /// takes the same one, so the Pending Requests panel lists them all in one place.
  public let permissionRequests = PermissionRequests()

  /// The clipboard drivers' typed clipboard requests reach. The app sets the general pasteboard.
  public var clipboard: (any ScriptClipboard)? {
    didSet {
      for controller in controllers { controller.clipboard = clipboard }
    }
  }

  /// What a program's first pane needs when no window is open to split: the applet types the
  /// window would declare, and the factory for an applet. The app sets it once.
  public struct ProgramPanes {
    public var declarations: [AppletTypeDeclaration]
    public var makeApplet: AppletFactory

    public init(declarations: [AppletTypeDeclaration], makeApplet: @escaping AppletFactory) {
      self.declarations = declarations
      self.makeApplet = makeApplet
    }
  }

  public var programPanes: ProgramPanes?

  /// The route a click on a path in a terminal goes through. The app sets it once the router
  /// exists.
  public weak var routedOpener: RoutedOpener? {
    didSet {
      for controller in controllers { controller.routedOpener = routedOpener }
    }
  }

  /// How long the quit waits, in all, for drivers to end on SIGTERM before their groups get
  /// SIGKILL. ADR-08 lets the main thread wait this long because the bound is fixed.
  public static let driverQuitGrace: TimeInterval = 0.5

  /// Lets every applet that settles accounts at quit do so, in every window. It runs before the
  /// script host stops, so what an applet posts still reaches the status history.
  public func settleAppletsForQuit() {
    for controller in controllers {
      for applet in controller.paneArea.applets { (applet as? any QuitSettling)?.settleForQuit() }
    }
  }

  /// Ends every running exec driver as the app quits. Each group gets SIGTERM at once, then one
  /// shared wait of at most `driverQuitGrace`, then SIGKILL for every group still there. The
  /// delayed SIGKILL of an ordinary close would never run, since the app exits first.
  public func endDriversForQuit() {
    for controller in controllers {
      for pane in controller.paneIDs {
        (controller.paneArea.applet(for: pane) as? any ControllerSuspending)?
          .endControllerForQuit()
      }
    }

    let channels = controllers.flatMap { $0.execAttachments.values.compactMap(\.channel) }

    for channel in channels { channel.close() }

    let deadline = Date().addingTimeInterval(Self.driverQuitGrace)

    for channel in channels { channel.finishForQuit(by: deadline) }
  }

  // MARK: Suspension

  /// Suspends every REPL helper and exec driver in every window that is running now.
  public func suspendAllControllers() {
    for controller in controllers { controller.suspendAllControllers() }
  }

  /// Continues every controller that uniterm suspended, in every window. One that something outside
  /// uniterm stopped is left alone.
  public func resumeAllControllers() {
    for controller in controllers { controller.resumeAllControllers() }
  }

  /// A controller's identity across windows. A driver's owner number is unique only within its
  /// window, so the window names it too.
  private struct StoppedOwner: Hashable {
    let window: UInt64
    let owner: GroupOwner
  }

  private var lastStoppedOwners: Set<StoppedOwner> = []

  /// How many times a change in what is stopped reached the other windows.
  private(set) var stoppedSurfaceRefreshes = 0

  /// A controller can hold groups and a grant in a window other than the one its process is shown
  /// in. Those windows drop a stopped controller's key indicator and palette rows too. They do it
  /// only when the set of stopped controllers changed, since every layout change calls here.
  func refreshStoppedControllerSurfaces(except origin: MainWindowController?) {
    var now: Set<StoppedOwner> = []

    for controller in controllers {
      for owner in controller.stoppedControllerOwners() {
        now.insert(StoppedOwner(window: controller.scriptWindowID, owner: owner))
      }
    }

    guard now != lastStoppedOwners else { return }

    lastStoppedOwners = now
    stoppedSurfaceRefreshes += 1

    for controller in controllers where controller !== origin {
      controller.refreshKeyIndicator()
      controller.dropStaleControllerRows()
    }
  }

  /// Shows the slot in every window while uniterm has suspended any controller, and clears it when
  /// none is left.
  func refreshSuspendedSlot() {
    let count = controllers.reduce(0) { $0 + $1.controllersSuspendedByUniterm().count }

    guard count > 0 else {
      guard windowStates.text(of: .suspendedControllers) != nil else { return }

      clearWindowState(.suspendedControllers)

      return
    }

    let label = "\(count) suspended"
    let text =
      count == 1
      ? "1 controller is suspended. \(SuspensionWording.pageCodeNote) Click to resume it."
      : "\(count) controllers are suspended. \(SuspensionWording.pageCodeNote) Click to resume them."

    guard
      windowStates.text(of: .suspendedControllers) != text
        || windowStates.label(of: .suspendedControllers) != label
    else { return }

    setWindowState(.suspendedControllers, text: text, label: label)
  }

  /// Opens the slot's menu at the pointer: each controller uniterm suspended with its Resume, then
  /// Resume All.
  public func presentSuspendedControllersMenu() {
    let menu = NSMenu()
    let actions = SuspendedMenuActions()
    var index = 0

    menu.autoenablesItems = false

    for controller in controllers {
      for entry in controller.suspendedMenuEntries() {
        let name = controller.window?.title ?? "window"
        let item = NSMenuItem(
          title: "\(entry.title) in \(name)", action: #selector(SuspendedMenuActions.run(_:)),
          keyEquivalent: "")

        item.target = actions
        item.setAccessibilityIdentifier("suspended-controllers-resume-\(index)")
        actions.add { [weak controller] in controller?.resume(entry.target) }
        item.tag = index
        menu.addItem(item)
        index += 1
      }
    }

    guard index > 0 else { return }

    menu.addItem(.separator())

    let all = NSMenuItem(
      title: "Resume All", action: #selector(SuspendedMenuActions.run(_:)), keyEquivalent: "")

    all.target = actions
    all.tag = index
    all.setAccessibilityIdentifier("suspended-controllers-resume-all")
    actions.add { [weak self] in self?.resumeAllControllers() }
    menu.addItem(all)

    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }

  /// The private folder that holds the verified copy of each driver package a pane runs. It is the
  /// folder the controllers' snapshots use, so one launch of the app clears both. Every window
  /// gets it as it opens.
  public var driverRunsRoot: URL? {
    didSet {
      for controller in controllers { controller.driverRunsRoot = driverRunsRoot }
    }
  }

  /// What opens a path inside a program's read scope, for scripts, controllers, and drivers. Every
  /// window gets it as it opens. The app sets it to the one that asks the lookup helpers, and until
  /// then every path is refused.
  public var scopedOpener: WindowScripting.ScopedOpener = WindowSet.noScopedOpener {
    didSet {
      for controller in controllers { controller.scopedOpener = scopedOpener }
    }
  }

  nonisolated static let noScopedOpener: WindowScripting.ScopedOpener = { _, _ in
    .failure(.unavailable)
  }

  /// What finds the images of a run's input folder. The app sets it to the one that asks the lookup
  /// helpers, and until then no image is found.
  public var imageFolderLookup: ImageFolderLookup = { _ in nil }

  /// Where a folder leads, for the read scopes and launch folders of drivers and their packages.
  /// Every window gets it as it opens. The app sets it to the one that asks the lookup helpers, and
  /// until then no folder is checked, so nothing is granted by one.
  public var folderResolver: FolderResolving = WindowSet.noFolderResolver {
    didSet {
      for controller in controllers { controller.folderResolver = folderResolver }
    }
  }

  nonisolated static let noFolderResolver: FolderResolving = { _ in
    .unchecked(FolderResolution.notConnectedReason)
  }

  /// As `folderResolver`, and it also says which parts of a folder's path are links. What a
  /// driver's remembered approval covers, and what a driver may read, is judged by this one.
  public var linkResolver: FolderResolving = WindowSet.noFolderResolver {
    didSet {
      for controller in controllers { controller.linkResolver = linkResolver }
    }
  }

  /// What ends a driver's process if the app dies. Every window gets it as it opens. Without one,
  /// drivers run unguarded.
  public var childRegistrar: (any ChildRegistrar)? {
    didSet {
      for controller in controllers { controller.childRegistrar = childRegistrar }
    }
  }

  /// Which connections act for which pane. Every window gets it as it opens.
  public weak var controllerAuthority: (any ControllerAuthority)? {
    didSet {
      for controller in controllers { controller.controllerAuthority = controllerAuthority }
    }
  }

  /// The remembered approvals of verified driver packages. Every window gets it as it opens.
  public weak var driverTrust: DriverTrust? {
    didSet {
      for controller in controllers { controller.driverTrust = driverTrust }
    }
  }

  /// The interpreter the user bound to each script driver package. Every window gets it as it
  /// opens.
  public weak var interpreterBindings: InterpreterBindings? {
    didSet {
      for controller in controllers { controller.interpreterBindings = interpreterBindings }
    }
  }

  /// Makes the scripting host this set's authority on controllers, and wires its reports. A
  /// controller's end takes its groups away in every window, and any change to who acts for a
  /// pane refreshes every pane's badge.
  public func wireControllers(to host: ScriptHost) {
    controllerAuthority = host
    driverTrust = host.driverTrust
    interpreterBindings = host.interpreterBindings
    host.onControllerEnded = { [weak self] id in self?.controllerEnded(id) }
    host.onControllersChanged = { [weak self] in self?.refreshControlMarks() }
  }

  /// Tells every pane's badge what to show now.
  public func refreshControlMarks() {
    for controller in controllers { controller.refreshControlMarks() }
  }

  /// A controller's authority ended. Every window takes away the groups it owned.
  public func controllerEnded(_ id: UInt64) {
    presenterWindows[id] = nil
    for controller in controllers { controller.controllerEnded(id) }
  }

  private func register(_ controller: MainWindowController) {
    controller.scriptWindowID = windowIDs.next()
    controller.placeIdentities = placeIdentities
    controller.windowSet = self
    controller.useResultBudget(resultBudget)
    controller.issueDriverOwner = { [unowned self] in
      lastDriverOwner += 1

      return lastDriverOwner
    }
    controller.raiseWindow = { [weak self] in self?.bringForward($0) }
    controller.controllerAuthority = controllerAuthority
    controller.driverTrust = driverTrust
    controller.interpreterBindings = interpreterBindings
    controller.launchAuthority = launchAuthority
    controller.adoptionRequests = adoptionRequests
    controller.driverRunsRoot = driverRunsRoot
    controller.childRegistrar = childRegistrar
    controller.scopedOpener = scopedOpener
    controller.folderResolver = folderResolver
    controller.linkResolver = linkResolver
    controller.permissionRequests = permissionRequests
    controller.clipboard = clipboard
    controller.routedOpener = routedOpener
    controller.onClose = { [weak self] controller in
      self?.windowDidClose(controller)
    }
    controller.onLayoutChange = { [weak self] in
      self?.paneChanges.notify()
      self?.onLayoutChange?()
    }
    controller.onInspectableChange = { [weak self] in self?.paneChanges.notify() }
    controller.onBecomeKey = { [weak self] controller in
      self?.noteKey(controller)
    }
    controller.onSessionStarted = { [weak self] windowID, pane, tab, pid, started, generation in
      self?.onSessionStarted?(windowID, pane, tab, pid, started, generation)
    }
    controller.onSessionEnded = { [weak self] windowID, pane, tab, pid, started in
      self?.onSessionEnded?(windowID, pane, tab, pid, started)
    }
    controller.onSuspensionChange = { [weak self, weak controller] in
      self?.refreshSuspendedSlot()
      self?.refreshStoppedControllerSurfaces(except: controller)
    }
    controller.visibleFrameProvider = visibleFrame
    controller.windowStates = windowStates
    controller.refreshMinimumSize()
    controllers.append(controller)
    layoutOrder.append(ObjectIdentifier(controller))
  }

  private func show(_ controller: MainWindowController, makeKey: Bool = true) {
    if heldDropped > 0 {
      let noun = heldDropped == 1 ? "message was" : "messages were"
      controller.statusCenter.post(
        level: heldDroppedLevel, text: "\(heldDropped) \(noun) dropped while no window was open.")
      heldDropped = 0
      heldDroppedLevel = .info
    }

    for message in held {
      controller.statusCenter.post(level: message.level, text: message.text)
    }
    held.removeAll()

    if makeKey {
      controller.showWindow(nil)
    } else {
      controller.showWindowWithoutKey()
    }

    onLayoutChange?()
  }

  /// Tells every applet in every window that the app is quitting and the layout is saved next.
  func prepareLayoutForQuit() {
    for controller in controllers { controller.prepareLayoutForQuit() }
  }

  /// The layout as a file holds it. Windows are listed oldest first, a kept window in its place
  /// among them.
  func savedLayout() -> SavedLayout {
    var entries: [SavedLayoutEntry] = []

    for id in layoutOrder {
      if let controller = controllers.first(where: { ObjectIdentifier($0) == id }) {
        if let window = controller.savedWindow() { entries.append(.window(window)) }
      } else if let kept = keptWindows.first(where: { ObjectIdentifier($0) == id }) {
        entries.append(.kept(kept.kept))
      }
    }

    return SavedLayout(entries: entries, keptMembers: keptMembers)
  }

  /// Opens a window when no main window is open, and says whether it did. A Dock click calls it.
  /// Only the set's own windows count, so the Settings window never stands in for a main one.
  public func openIfNone() throws -> Bool {
    guard controllers.isEmpty else { return false }

    try open()
    return true
  }

  /// Whether `controller`'s window is one of the set's open windows. A window leaves the set as it
  /// closes, before its controller is released.
  func holds(_ controller: MainWindowController) -> Bool {
    controllers.contains { $0 === controller }
  }

  /// Shows an outcome whose window has closed, when no window is open. The default is an alert,
  /// so the user hears at once. Tests replace it.
  var presentOrphanedOutcome: @MainActor (AppletNotice) -> Void = WindowSet.runOutcomeAlert

  /// Shows the outcome of the user's work whose window closed before the work ended. The active
  /// window's bar shows it, with the host as its source, since a pane number from the closed window
  /// names another pane here. It always takes a turn on the bar, since the pane that might have
  /// explained it is gone. With no window open, it shows in an alert at once instead of waiting
  /// for a window, since a quit before then would lose it.
  func deliverOrphaned(_ notice: AppletNotice) {
    guard let controller = activeController else { return presentOrphanedOutcome(notice) }

    controller.statusCenter.deliver(
      .message, level: notice.level, source: .uniterm, text: notice.text)
  }

  private static let runOutcomeAlert: @MainActor (AppletNotice) -> Void = { notice in
    let alert = NSAlert()
    alert.alertStyle = notice.level == .info ? .informational : .warning
    alert.messageText = notice.text
    alert.addButton(withTitle: "OK")
    alert.runModal()
  }

  /// Posts to the active window. With no window open, the message waits and goes to the next
  /// window that opens. The wait is bounded. Past the limit, the oldest info or warning goes
  /// first, and an error goes only when every held message is one. What goes is counted, and the
  /// next window shows one message that says so, at the most severe level lost.
  ///
  /// The message carries the host's identity. A caller cannot name another source.
  public func post(level: StatusLevel, text: String) {
    guard let controller = activeController else {
      if held.count >= Self.heldLimit {
        let index = held.firstIndex { $0.level != .error } ?? 0
        heldDroppedLevel = max(heldDroppedLevel, held[index].level)
        heldDropped += 1
        held.remove(at: index)
      }

      held.append(
        (level, StatusText.bounded(text, maximumBytes: StatusPolicy.standard.maximumTextBytes)))
      return
    }

    controller.statusCenter.post(level: level, text: text)
  }

  /// Posts a line that a program made uniterm post, such as a pending request or a refused
  /// connection. Each kind posts at most one line per interval, and the line counts the ones it
  /// folded. Every folded event stays in the list or log that holds it.
  public func post(_ kind: ProgramLineKind, level: StatusLevel, text: String) {
    var bound = programLines[kind] ?? ProgramLineBound(kind: kind)
    let line = bound.note(text, at: lineClock())

    programLines[kind] = bound

    if let line { post(level: level, text: line) }
  }

  /// The most messages the set holds while no window is open. The oldest go first.
  static let heldLimit = 32

  /// Issues a non-pane producer an identity that no other producer shares. The identity belongs to
  /// the active window's center, so it is not valid in another window.
  public func requestProducer(kind: StatusProducerKind, name: String) -> ProducerRequest {
    guard let center = activeController?.statusCenter else { return .noWindow }

    return center.requestProducer(kind: kind, name: name)
  }

  /// Makes the producer of a script's source in the window that holds its pane, so a pane's
  /// number names that pane where the line shows, and one source has one center. A source with no
  /// window posts to the active window. A source whose window is gone gets no producer, since
  /// another window's pane of the same number is a different pane.
  public func requestProducer(for request: ScriptSourceRequest) -> ProducerRequest {
    let center: StatusCenter?

    if let window = request.window {
      center = controllers.first { $0.scriptWindowID == window }?.statusCenter
    } else {
      center = activeController?.statusCenter
    }

    guard let center else { return .noWindow }

    return center.requestProducer(for: request)
  }

  /// Makes a move that takes something from the user for a program, under its source's budget. The
  /// check, the move, and the spend run in one turn of the main actor. The budget is spent only
  /// when the move happened, so a command refused before any effect, or a focus move AppKit
  /// refuses, costs nothing. A source with no turns left is refused with `rate-limited`, the move
  /// never runs, and the first refusal of a stretch tells the user.
  public func takeTurn(
    _ kind: ProgramBudgetKind, for source: ProgramBudgetSource?, move: () -> Bool
  ) throws(AppletCommandError) -> Bool {
    guard let source else { throw AppletCommandError(.failed, ProgramBudgetKind.noSourceText) }

    switch gate(kind, for: source, move) {
    case .moved: return true
    case .notMoved: return false
    case .refused: throw AppletCommandError(.rateLimited, kind.refusalText)
    }
  }

  /// How long until a source may take a turn of the kind, or nil when it may now. A nil source is
  /// no program's command and never may. It spends and posts nothing.
  public func secondsUntilTurn(
    _ kind: ProgramBudgetKind, for source: ProgramBudgetSource?
  ) -> TimeInterval? {
    guard let source else { return .infinity }

    return programBudgets.secondsUntilTurn(kind, for: source.key)
  }

  /// Tells the user that a program ran out of turns of the kind, once for the stretch, for a
  /// refusal made outside the gate. It spends nothing.
  public func noteRefusal(_ kind: ProgramBudgetKind, for source: ProgramBudgetSource?) {
    guard let source, programBudgets.noteRefusal(kind, for: source.key) else { return }

    postLimitLine(for: source, kind: kind)
  }

  /// Refuses a program that has no turn of the kind, and spends nothing. A command that stages work
  /// before it takes effect asks first, so a program past its budget builds nothing.
  public func refuseIfSpent(
    _ kind: ProgramBudgetKind, for source: ProgramBudgetSource
  ) throws(ScriptCallError) {
    guard programBudgets.canSpend(kind, for: source.key) else {
      throw refusal(of: kind, for: source)
    }
  }

  /// Checks the budget, makes the move, and spends only when it produced a result, in one turn of
  /// the main actor. A move that throws or answers nil costs nothing. The check, the move, and the
  /// spend share the turn, so no other command spends between them.
  public func spend<Result, Failure: Error>(
    _ kind: ProgramBudgetKind, for source: ProgramBudgetSource,
    _ move: () throws(Failure) -> Result?
  ) throws -> Result? {
    var result: Result?

    let outcome = try gate(kind, for: source) { () throws(Failure) -> Bool in
      result = try move()

      return result != nil
    }

    if case .refused = outcome { throw ScriptCallError(.rateLimited, kind.refusalText) }

    return result
  }

  /// The one path every gated move takes. The budget owns the check, the move, and the spend. The
  /// first refusal of a stretch tells the user here, so each caller keeps only its own error type.
  private func gate<Failure: Error>(
    _ kind: ProgramBudgetKind, for source: ProgramBudgetSource,
    _ move: () throws(Failure) -> Bool
  ) throws(Failure) -> ProgramBudgets.Outcome {
    let outcome = try programBudgets.take(kind, for: source.key, move: move)

    if outcome == .refused(first: true) { postLimitLine(for: source, kind: kind) }

    return outcome
  }

  /// Spends a turn now for an effect that lands later. The turn travels with the queued request as
  /// proof of payment, so the later step neither checks nor spends again. Only the gate makes one.
  public func payTurn(
    _ kind: ProgramBudgetKind, for source: ProgramBudgetSource
  ) throws(ScriptCallError) -> PaidTurn {
    try refuseIfSpent(kind, for: source)

    programBudgets.spend(kind, for: source.key)

    return PaidTurn(kind: kind, source: source)
  }

  /// Gives back the turn of a payment whose effect never happened. Only a caller that holds the
  /// proof can ask, so a turn is given back once for each time it was paid.
  func refund(_ paid: PaidTurn) {
    programBudgets.refund(paid.kind, for: paid.source.key)
  }

  private func refusal(
    of kind: ProgramBudgetKind, for source: ProgramBudgetSource
  ) -> ScriptCallError {
    if programBudgets.noteRefusal(kind, for: source.key) { postLimitLine(for: source, kind: kind) }

    return ScriptCallError(.rateLimited, kind.refusalText)
  }

  /// Tells the user a program ran out of a kind of turn, from uniterm and not from the program. It
  /// shows in the window where the program acts, or in the active window when it has none. It goes
  /// around the app's fold of repeated refusals, so each source's first one is named.
  private func postLimitLine(for source: ProgramBudgetSource, kind: ProgramBudgetKind) {
    let text = source.limitLine(for: kind)

    guard
      let controller = source.window.flatMap({ window in
        controllers.first { $0.scriptWindowID == window }
      }) ?? activeController
    else { return post(level: .warning, text: text) }

    controller.statusCenter.post(level: .warning, text: text)
  }

  /// Ends a script source whose session ended, in the window that holds its pane. Its budgets end
  /// with it, since a session's key never recurs.
  public func endScriptSource(window: UInt64, key: String) {
    programBudgets.end(source: key)

    controllers.first { $0.scriptWindowID == window }?.statusCenter.endScriptSource(key: key)
  }

  private func windowDidClose(_ controller: MainWindowController) {
    controllers.removeAll { $0 === controller }
    layoutOrder.removeAll { $0 == ObjectIdentifier(controller) }
    refreshSuspendedSlot()
    let sourcedHere = Set(
      presenterWindows.compactMap { owner, windows in
        windows.source == controller.scriptWindowID ? owner : nil
      })
    controllerAuthority?.revokeControllers(sourcedHere)
    for owner in sourcedHere { controllerEnded(owner) }
    onScriptWindowClosed?(controller.scriptWindowID)
    placeIdentities.forget(window: controller.scriptWindowID)
    launchAuthority.windowClosed(controller.scriptWindowID)

    let window = controller.scriptWindowID

    adoptionRequests.withdraw { $0.window == window }

    permissionRequests.end { requester in
      switch requester {
      case .driver(let id, _, _), .terminal(let id, _), .paneScripts(let id, _),
        .restoredGroup(let id, _):
        return id == window

      case .connection, .controllerVersion, .directClient, .launchSender, .launchEvent,
        .unboundOpen:
        return false
      }
    }

    keyOrder.removeAll { $0 === controller }
    closing.append(controller)
    paneChanges.notify()
    onLayoutChange?()

    Task { @MainActor [weak self] in
      self?.closing.removeAll { $0 === controller }
    }
  }
}

/// The actions of the suspended-controllers menu. A menu item holds its target weakly, so one
/// object keeps every item's closure alive while the menu shows.
@MainActor
private final class SuspendedMenuActions: NSObject {
  private var actions: [() -> Void] = []

  func add(_ action: @escaping () -> Void) {
    actions.append(action)
  }

  @objc func run(_ item: NSMenuItem) {
    guard actions.indices.contains(item.tag) else { return }

    actions[item.tag]()
  }
}

/// A turn spent at admission for an effect that lands later, such as `uniterm open`'s drain. Only
/// `WindowSet` makes one, so a request that carries it was checked and charged.
public struct PaidTurn: Sendable, Equatable {
  public let kind: ProgramBudgetKind
  public let source: ProgramBudgetSource

  fileprivate init(kind: ProgramBudgetKind, source: ProgramBudgetSource) {
    self.kind = kind
    self.source = source
  }
}
