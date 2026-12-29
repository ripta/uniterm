import AppKit
import AppletKit
import ControllerPackage
import DirectoryResolution
import FileRouting
import Foundation
import LookupPool
import PaneModel
import QuestionForm
import QuestionsApplet
import ScriptHost
import ScriptWire
import SourceAccess
import StatusKit

/// The window side of the host API. It answers a script's calls about windows, panes, and tabs
/// from the live windows of one `WindowSet`.
///
/// Every function runs on the main actor, starts nothing that waits, and checks each argument
/// before it touches a window. A reference is looked up by its IDs in this launch. An ID that is
/// not open names nothing, so it can never name a different window, pane, or tab.
///
/// Every target is checked against the caller's authority when the call runs. The rules are the
/// ones `ScriptWindowAPI` states.
@MainActor
public final class WindowScripting: ScriptWindowAPI {
  /// The applets a script may start, by the kind name it passes.
  nonisolated static let kinds: [(name: String, choice: AppletChoice)] = [
    ("terminal", .terminalShell),
    ("data-viewer", .dataViewer),
    ("map-viewer", .mapViewer(region: nil)),
    ("image-viewer", .imageViewer),
    ("text-viewer", .textViewer),
    ("browser", .browser),
    ("canvas", .canvas),
    ("file-explorer", .fileExplorer),
  ]

  /// The longest title or directory reported for a pane, in UTF-8 bytes. Both come from programs.
  static let maxReportedBytes = 256

  /// What opens one path inside a scope. A test replaces it with one that blocks.
  public typealias ScopedOpener =
    @Sendable (String, ReadScope) async -> Result<OpenedPath, ScopedOpenError>

  /// The most path walks one caller may have running at once. A walk asks a lookup helper about a
  /// program-chosen path, which waits for as long as a dead network mount takes. A walk past the
  /// bound is not made, and its refusal says only that earlier ones are still running.
  public static let defaultMaxWalksPerCaller = 4

  static let tooManyWalks = "Too many earlier paths are still being looked up."

  /// The opener the app uses, which asks the lookup helpers, one for each drive.
  public static func scopedOpener(over pool: LookupPool) -> ScopedOpener {
    { path, scope in await ScopedLookupOpen.open(path: path, in: scope, over: pool) }
  }

  /// What the app finds the images of a run's input folder with.
  public nonisolated static func imageFolderLookup(over pool: LookupPool) -> ImageFolderLookup {
    HelperImageFolderLookup.over(pool)
  }

  private let windows: WindowSet

  private var identities: PlaceIdentities { windows.placeIdentities }
  private let directories: DirectoryResolver
  /// Set only by a test. Otherwise the window set's opener is used.
  private let testOpener: ScopedOpener?
  private var scopedOpener: ScopedOpener { testOpener ?? windows.scopedOpener }
  private let maxWalksPerCaller: Int
  private let sheetSleeper: RoutedOpener.SheetSleeper
  private let appIsActive: @MainActor () -> Bool

  private var preparingPresenterWindows: Set<UInt64> = []
  private var placingPresenterWindows: Set<UInt64> = []
  var togglePresenterFullScreen: @MainActor (NSWindow, Bool) async throws -> Void =
    PresenterFullScreen.toggle

  /// Whether a window is in full screen. A test replaces it, since a window that is not on a real
  /// screen cannot enter full screen.
  var isInFullScreen: @MainActor (NSWindow) -> Bool = { $0.styleMask.contains(.fullScreen) }

  /// The connections whose first pane is opening now. The open waits for a sheet to leave, and a
  /// second first open from the same program must not land in another window meanwhile.
  private var firstOpens: Set<UInt64> = []
  private var walksRunning: [UInt64: Int] = [:]

  /// The windows where a question a program's file open raised is up, by script window ID.
  private var scriptOpenQuestionWindows: Set<UInt64> = []

  /// `directories` is the app's resolver. It decides whether a directory a script names is a folder
  /// here, off the main thread, since a stat on a hung network mount does not return. A test hands
  /// it an existence check of its own.
  public init(
    windows: WindowSet,
    directories: DirectoryResolver,
    scopedOpener: ScopedOpener? = nil,
    maxWalksPerCaller: Int = WindowScripting.defaultMaxWalksPerCaller,
    sheetSleeper: @escaping RoutedOpener.SheetSleeper = RoutedOpener.sheetPoll,
    appIsActive: @escaping @MainActor () -> Bool = { NSApp.isActive }
  ) {
    self.sheetSleeper = sheetSleeper
    self.appIsActive = appIsActive
    self.windows = windows
    self.directories = directories
    testOpener = scopedOpener
    self.maxWalksPerCaller = maxWalksPerCaller
  }

  // MARK: Forms

  public func openForm(
    _ spec: FormSpec, requester: FormRequester, caller: ScriptCaller, payment: FormPayment,
    resolved: @escaping @MainActor (FormOutcome) -> Void
  ) throws -> ScriptValue {
    let controller = try window(of: caller)

    guard controller.paneActionsEnabled else { throw Self.waitingForAnAnswer }

    let asker = caller.pane ?? controller.memberPanes(ofOwner: owner(of: caller)).last

    // An external program may hold no pane of its own, when its only pane is a Questions pane.
    guard asker != nil || caller.isExternal else { throw Self.noPaneOpen }

    let placed = try pay(payment) {
      () throws(ScriptCallError) -> (pane: NodeID, tab: AppletTabID) in
      try controller.openForm(spec, requester: requester, asker: asker, resolved: resolved)
    }

    return ids(controller, pane: placed.pane, tab: placed.tab)
  }

  /// Runs the move that places a form. A form the user's last submission covers moves with no
  /// turn. Any other form spends a question turn only once it is placed.
  private func pay<Result>(
    _ payment: FormPayment, _ move: () throws(ScriptCallError) -> Result
  ) throws -> Result {
    switch payment {
    case .credit:
      return try move()

    case .turn(let source):
      let placed = try windows.spend(
        .questions, for: source, { () throws(ScriptCallError) -> Result? in try move() })

      guard let placed else { throw ScriptCallError.failed("the form did not open") }

      return placed
    }
  }

  public func openFirstForm(
    _ spec: FormSpec, requester: FormRequester, caller: ScriptCaller, payment: FormPayment,
    stillAllowed: @MainActor () throws -> Void, windowOpened: @MainActor (UInt64) -> Void,
    resolved: @escaping @MainActor (FormOutcome) -> Void
  ) async throws -> ScriptValue {
    guard case .external(nil) = caller.source else {
      throw ScriptCallError.refused("this program has a window, so its form opens there")
    }

    guard firstOpens.insert(caller.connection).inserted else {
      throw ScriptCallError.busy(
        "This program's first pane is still opening. Wait for it, then ask the next form.")
    }

    defer { firstOpens.remove(caller.connection) }

    await waitForSheetToDetach(from: windows.launchAnchorController?.window)

    try stillAllowed()

    return try pay(payment) { () throws(ScriptCallError) -> ScriptValue in
      if let anchor = windows.launchAnchor(), anchor.controller.paneActionsEnabled {
        do throws(ScriptCallError) {
          let placed = try anchor.controller.openForm(
            spec, requester: requester, asker: nil, beside: anchor.pane, resolved: resolved)

          windowOpened(anchor.controller.scriptWindowID)

          return ids(anchor.controller, pane: placed.pane, tab: placed.tab)
        } catch {
          // A refusal means no room beside the focused pane, so the form takes a window of its own.
          guard error.kind == .refused else { throw error }
        }
      }

      let applet = QuestionsApplet()
      let controller: MainWindowController

      do {
        controller = try windows.open(routing: applet, makeKey: appIsActive())
      } catch {
        applet.close()

        throw ScriptCallError.refused("the window did not open: \(error.localizedDescription)")
      }

      let placed: (pane: NodeID, tab: AppletTabID)

      do throws(ScriptCallError) {
        placed = try controller.openForm(
          spec, requester: requester, asker: nil, resolved: resolved)
      } catch {
        controller.window?.close()

        throw error
      }

      windowOpened(controller.scriptWindowID)

      return ids(controller, pane: placed.pane, tab: placed.tab)
    }
  }

  public func discardForm(requester key: String, window: UInt64) {
    windows.controller(forScriptWindow: window)?.discardForm(requester: key)
  }

  public func endForms(requester key: String, window: UInt64) {
    windows.controller(forScriptWindow: window)?.endForm(requester: key)
  }

  // MARK: Lists

  /// The identities of a pane, with those of its window and of one of its tabs when it has one.
  private func idFields(
    _ controller: MainWindowController, pane: NodeID, tab: AppletTabID? = nil
  ) -> [String: ScriptValue] {
    ListPanesProjection.idFields(
      window: controller.scriptWindowID, pane: pane, tab: tab, identities: identities)
  }

  private func ids(
    _ controller: MainWindowController, pane: NodeID, tab: AppletTabID? = nil
  ) -> ScriptValue {
    .record(idFields(controller, pane: pane, tab: tab))
  }

  /// The tab a pane opens with, which a new pane answers with beside the pane.
  private func firstTab(of pane: NodeID, in controller: MainWindowController) -> AppletTabID? {
    controller.paneArea.applet(for: pane)?.publishedTabs[0]?.id
  }

  /// The caller's source window, followed by any window the live run opened. A disconnected
  /// caller sees only its binding. Its source record carries only the window, pane, and control,
  /// and its opened record carries only the window and the opened mark, with no title or zoom.
  public func listWindows(caller: ScriptCaller) throws -> ScriptValue {
    let controller = try window(of: caller)

    guard let ownPane = caller.pane else {
      try requireSomeAuthority(caller, in: controller)

      var fields = ["window-id": ScriptValue.string(identities.window(controller.scriptWindowID))]
      fields["zoom"] = zoomReport(in: controller, for: caller)
      return .array([.record(fields)])
    }

    let access = controller.control(of: ownPane).access

    var fields = idFields(controller, pane: ownPane)

    fields["control"] = .string(access.rawValue)

    if access == .remoteControlled {
      fields["title"] = .string(Self.reported(controller.window?.title ?? ""))
      fields["key"] = .bool(controller.window?.isKeyWindow == true)
      fields["zoom"] = zoomReport(in: controller, for: caller)
    }

    var records: [ScriptValue] = [.record(fields)]

    if let record = windows.presenterWindows[caller.connection],
      let opened = windows.controller(forScriptWindow: record.opened)
    {
      var openedFields: [String: ScriptValue] = [
        "window-id": .string(identities.window(record.opened)),
        "opened": .bool(true),
      ]

      if access == .remoteControlled {
        openedFields["title"] = .string(Self.reported(opened.window?.title ?? ""))
        openedFields["zoom"] = zoomReport(in: opened, for: caller)
      }

      records.append(.record(openedFields))
    }

    return .array(records)
  }

  public func openWindow(
    layout: String, caller: ScriptCaller,
    powers: @escaping @MainActor () -> Set<ControllerPermission>, budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    let source = try window(of: caller)

    guard !caller.isExternal else { throw Self.noSuchPlace }

    guard windows.presenterWindows[caller.connection] == nil,
      preparingPresenterWindows.insert(caller.connection).inserted
    else { throw ScriptCallError.refused("This run can open one window.") }

    defer { preparingPresenterWindows.remove(caller.connection) }

    let initial = windows.presenterDisplays()

    guard initial.audience != nil else { return .record(initial.reply) }

    let request = try LayoutRequest.parse(
      layout, window: source.scriptWindowID, declarations: source.appletTypes,
      identities: identities)
    let owner = owner(of: caller)
    let tree: PaneTree

    do {
      tree = try PaneTree(opening: request.plan, for: owner)
    } catch {
      throw ScriptCallError.badArgument(String(describing: error))
    }

    let resolved = try await directories.named(
      request.panes.compactMap(\.directory), stillAllowed: stillAllowed)

    try stillAllowed()
    guard try window(of: caller) === source else { throw Self.noSuchPlace }

    if request.needsBrowserNavigation, !powers().contains(.browserNavigation) {
      throw ScriptCallError.refused(LayoutRequest.navigationRefusal)
    }

    let settled = windows.presenterDisplays()

    guard settled.audience != nil, let primary = settled.primary else {
      return .record(settled.reply)
    }

    guard let factory = windows.programPanes?.makeApplet else { throw Self.noWindowToOpenIn }

    try windows.refuseIfSpent(.opening, for: budget)

    var applets: [NodeID: any Applet] = [:]

    do {
      for (id, pane) in zip(tree.paneIDs, request.panes) {
        let named = pane.directory.flatMap { resolved[$0] }.map { StartDirectory.resolved($0) }
        let applet = try factory(pane.choice, named)
        applets[id] = applet

        guard
          AppletTypeDeclaration.supportedControl(
            forType: applet.typeID, in: source.appletTypes
          ).contains(pane.combination), pane.exec == nil || applet is any AppletCommandHandling
        else {
          throw ScriptCallError.refused(
            "a \(pane.kind) pane does not support \(pane.combination) control")
        }
      }

      let prepared = PreparedWindowPanes(
        tree: tree, applets: applets, requests: request.panes, owner: owner)
      let opened = try windows.spend(.opening, for: budget) {
        try windows.open(presenter: prepared, on: primary, source: source.scriptWindowID)
      }

      guard let controller = opened else {
        throw ScriptCallError.refused("the window did not open")
      }

      var reply = settled.reply
      reply["window-id"] = .string(identities.window(controller.scriptWindowID))
      reply["panes"] = .array(
        controller.paneIDs.map { ids(controller, pane: $0, tab: firstTab(of: $0, in: controller)) })
      return .record(reply)
    } catch {
      for applet in applets.values { applet.close() }

      if case PaneLayoutError.noRoom = error { throw MainWindowController.layoutFailure(error) }

      throw error
    }
  }

  public func placeWindow(
    caller: ScriptCaller, budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    let source = try window(of: caller)
    let id = source.scriptWindowID

    guard !caller.isExternal, let window = source.window else { throw Self.noSuchPlace }

    guard placingPresenterWindows.insert(id).inserted else {
      throw ScriptCallError.busy("The source window is already moving.")
    }

    defer { placingPresenterWindows.remove(id) }

    var displays = windows.presenterDisplays()

    guard let target = displays.audience else { return .record(displays.reply) }

    try stillAllowed()

    let isFullScreen = isInFullScreen(window)

    if isFullScreen, window.screen?.frame == target, displays.outcome == .fullScreen {
      return .record(displays.reply)
    }

    // The move waits on full-screen transitions, so the turn is paid before the first effect. A
    // window already where it belongs moves nothing, so a loop of calls cannot pull it back.
    var paid: PaidTurn?

    if isFullScreen || displays.outcome == .fullScreen || window.frame != target {
      paid = try windows.payTurn(.opening, for: budget)
    }

    if isFullScreen {
      do {
        try await togglePresenterFullScreen(window, false)
      } catch {
        // A transition that failed with the window still in full screen moved nothing, so the turn
        // goes back. One that left full screen moved the window, and keeps its turn.
        if let paid, isInFullScreen(window) { windows.refund(paid) }

        let reason = (error as? ScriptCallError)?.text ?? error.localizedDescription
        throw ScriptCallError.failed(
          "The window may have left full screen before placement stopped. \(reason)")
      }

      do {
        try stillAllowed()

        guard try self.window(of: caller) === source else { throw Self.noSuchPlace }
      } catch let error as ScriptCallError {
        throw ScriptCallError(
          error.kind, "The window left full screen before placement stopped. \(error.text)")
      }

      displays = windows.presenterDisplays()
    }

    guard let audience = displays.audience else { return .record(displays.reply) }

    if displays.outcome == .fullScreen {
      let width = min(window.frame.width, audience.width)
      let height = min(window.frame.height, audience.height)
      window.setFrame(
        NSRect(
          x: audience.midX - width / 2, y: audience.midY - height / 2, width: width, height: height),
        display: true)
      do {
        try await togglePresenterFullScreen(window, true)
      } catch {
        let reason = (error as? ScriptCallError)?.text ?? error.localizedDescription
        throw ScriptCallError.failed(
          "The source window moved, but full screen did not finish. \(reason)")
      }
    } else {
      window.setFrame(audience, display: true)
    }

    return .record(displays.reply)
  }

  /// What a caller may know of a window's zoom: the zoomed pane's identity, and who made the zoom.
  ///
  /// The origin is `user` for a zoom with no owner, `this-run` when the caller's own connection
  /// made it, and `another-controller` otherwise. It never names the other controller, so a run
  /// learns only whether the zoom is its own. Both `list-windows` and the zoom calls report through
  /// here, so they cannot disagree. A window that is not zoomed has no report.
  private func zoomReport(in controller: MainWindowController, for caller: ScriptCaller)
    -> ScriptValue?
  {
    guard let zoom = controller.paneArea.zoom else { return nil }

    let origin: String
    if let owner = zoom.owner {
      origin = owner == self.owner(of: caller) ? "this-run" : "another-controller"
    } else {
      origin = "user"
    }

    var fields = idFields(controller, pane: zoom.pane)
    fields["origin"] = .string(origin)
    return .record(fields)
  }

  public func setPaneZoom(
    _ zoom: Bool, target: ScriptTarget, caller: ScriptCaller, budget: ProgramBudgetSource
  ) throws -> ScriptValue {
    _ = try window(of: caller)

    guard case .place(let identity) = target,
      case .pane(let window, let pane)? = identities.place(of: identity),
      let controller = reachableWindow(window, for: caller),
      window != caller.window || pane != caller.pane,
      controller.control(of: pane).access == .remoteControlled,
      owns(pane, caller, in: controller)
    else {
      return .record(["outcome": .string("not-a-member")])
    }

    if zoom {
      if let report = zoomReport(in: controller, for: caller) {
        return .record(["outcome": .string("already-zoomed"), "zoom": report])
      }

      _ = try windows.spend(.selection, for: budget) {
        controller.paneArea.beginZoom(
          pane, owner: owner(of: caller),
          keyboard: controller.window?.isKeyWindow == true
            && controller.window?.attachedSheet == nil && !controller.isPaletteVisible)

        return true
      }

      return .record([
        "outcome": .string("zoomed"), "zoom": zoomReport(in: controller, for: caller) ?? .null,
      ])
    }

    guard controller.paneArea.zoom?.pane == pane else {
      return .record(["outcome": .string("not-zoomed")])
    }

    _ = try windows.spend(.selection, for: budget) {
      controller.paneArea.endZoom()

      return true
    }

    return .record(["outcome": .string("unzoomed")])
  }

  public func listPanes(
    window: String, caller: ScriptCaller, access: ReadAccess = .none
  ) throws
    -> ScriptValue
  {
    if caller.window == nil { throw ScriptCallError.openAPaneFirst }

    guard case .window(let id)? = identities.place(of: window),
      let controller = reachableWindow(id, for: caller)
    else { return .null }

    try requireSomeAuthority(caller, in: controller)

    let finder = finder(for: caller, in: controller)
    var panes: [ScriptValue] = []

    for pane in controller.paneIDs where isAuthorized(pane, for: caller, in: controller) {
      guard let applet = controller.paneArea.applet(for: pane) else { continue }

      let shown = ListPanesProjection.shown(applet, access: access)

      guard
        let snapshot = controller.snapshot(
          of: pane, reading: ListPanesProjection.fields(shown: shown))
      else { continue }

      panes.append(
        ListPanesProjection.record(
          snapshot, shown: shown,
          tabShown: { [weak applet] tab in
            guard let applet else { return false }

            return ListPanesProjection.shown(applet, tab: tab, access: access)
          },
          tabTitle: { ListPanesProjection.programTitle(of: $0, in: applet) },
          controller: controller, finder: finder, identities: identities))
    }

    return .array(panes)
  }

  public func find(_ query: ScriptFindQuery, caller: ScriptCaller, access: ReadAccess) throws
    -> ScriptValue
  {
    if caller.window == nil { throw ScriptCallError.openAPaneFirst }

    let controller = try window(of: caller)

    try requireSomeAuthority(caller, in: controller)

    let results = try controller.find(
      PlaceQuery(query), for: finder(for: caller, in: controller), access: access)

    return .array(results.map(\.script))
  }

  /// What a find needs to know of the caller: who it is, the pane and tab it runs in, and the
  /// panes it may address.
  private func finder(for caller: ScriptCaller, in controller: MainWindowController) -> PlaceFinder
  {
    let source = caller.window == controller.scriptWindowID

    return PlaceFinder(
      grant: Self.grant(of: caller), owner: owner(of: caller),
      sourcePane: source ? caller.pane : nil,
      sourceTab: source ? captureCaller(for: caller).sourceTab : nil,
      drivesAllTabsOfSourcePane: false,
      mayAddress: { [self] in isAuthorized($0, for: caller, in: controller) })
  }

  // MARK: Opening

  /// The access is checked against the applet type before anything waits or opens. The target is
  /// resolved after the directory check, so a pane disconnected or a controller revoked meanwhile
  /// stops the call.
  public func openPane(
    kind: String, beside: ScriptTarget, axis: ScriptAxis?, directory: String?,
    access: ScriptPaneAccess, caller: ScriptCaller, budget: ProgramBudgetSource,
    stillAllowed: @MainActor () throws -> Void = {},
    windowOpened: @MainActor (UInt64) -> Void = { _ in }
  ) async throws -> ScriptValue {
    guard let choice = Self.kinds.first(where: { $0.name == kind })?.choice else {
      let names = Self.kinds.map { ":\($0.name)" }.joined(separator: ", ")

      throw ScriptCallError.badArgument("the applet kind is not known. The kinds are \(names)")
    }

    let mode: PaneAccessMode = access == .remoteControlled ? .remoteControlled : .disconnected
    let combination = ControlCombination(access: mode, driver: .none)

    let declarations = try declarations(for: caller)

    guard
      AppletTypeDeclaration.supportedControl(forType: kind, in: declarations).contains(combination)
    else {
      throw ScriptCallError.refused("a \(kind) pane does not support \(combination) control")
    }

    var named: ResolvedDirectory?

    if let directory {
      guard choice != .browser else {
        throw ScriptCallError.badArgument("a browser has no directory")
      }

      named = try await checkDirectory(directory, stillAllowed: stillAllowed)
    }

    try stillAllowed()

    let requested: Axis? = axis.map { $0 == .row ? .row : .column }

    if caller.isExternal {
      return try await openExternalPane(
        kind: kind, choice: choice, beside: beside, axis: requested, directory: named,
        mode: mode, caller: caller, budget: budget, stillAllowed: stillAllowed,
        windowOpened: windowOpened)
    }

    let (controller, pane, _, _) = try resolve(beside, for: caller, needing: .pane)

    guard controller.paneActionsEnabled else { throw Self.waitingForAnAnswer }

    guard let split = controller.splitAxis(for: pane, requested: requested) else {
      throw ScriptCallError.refused("the pane has no room to split")
    }

    let start =
      named.map { StartDirectory.resolved($0) } ?? controller.directory(of: pane).map { .held($0) }

    guard
      let created = try windows.spend(
        .opening, for: budget,
        {
          controller.openPane(
            choice, typeID: kind, axis: split, from: pane, directory: start,
            owner: GroupOwner(connection: caller.connection), access: mode)
        })
    else { throw ScriptCallError.refused("the pane did not open. The status bar says why") }

    return ids(controller, pane: created, tab: firstTab(of: created, in: controller))
  }

  /// The applet types the caller's window declares. An external program with no window yet is told
  /// the types of the window its first pane will open in.
  private func declarations(for caller: ScriptCaller) throws -> [AppletTypeDeclaration] {
    if case .external(nil) = caller.source {
      if let controller = windows.launchAnchorController { return controller.appletTypes }

      guard let programPanes = windows.programPanes else { throw Self.noWindowToOpenIn }

      return programPanes.declarations
    }

    return try window(of: caller).appletTypes
  }

  static let noWindowToOpenIn = ScriptCallError.refused(
    "uniterm has no window to open a pane in, and cannot make one now")

  /// An external program's open. Naming a pane it can reach opens beside that pane. A name that
  /// does not resolve to one of those panes, whether it is unknown or out of reach, is refused with
  /// the same message, which points at the own-window form.
  private func openExternalPane(
    kind: String, choice: AppletChoice, beside: ScriptTarget, axis: Axis?,
    directory: ResolvedDirectory?, mode: PaneAccessMode, caller: ScriptCaller,
    budget: ProgramBudgetSource,
    stillAllowed: @MainActor () throws -> Void, windowOpened: @MainActor (UInt64) -> Void
  ) async throws -> ScriptValue {
    let owner = owner(of: caller)

    if beside != .ownWindow {
      guard caller.window != nil, let named = try? resolve(beside, for: caller, needing: .pane)
      else {
        throw Self.namesOwnPane
      }

      return try openInWindow(
        named.0, beside: named.1, kind: kind, choice: choice, axis: axis, directory: directory,
        mode: mode, owner: owner, budget: budget)
    }

    if let controller = try? window(of: caller) {
      let anchor = try Self.externalAnchor(in: controller, for: owner)

      return try openInWindow(
        controller, beside: anchor, kind: kind, choice: choice, axis: axis, directory: directory,
        mode: mode, owner: owner, budget: budget)
    }

    guard caller.window == nil else { throw Self.sourceEnded }

    guard firstOpens.insert(caller.connection).inserted else {
      throw ScriptCallError.busy(
        "This program's first pane is still opening. Wait for it, then open the next.")
    }

    defer { firstOpens.remove(caller.connection) }

    return try await openFirstPane(
      kind: kind, choice: choice, axis: axis, directory: directory, mode: mode, owner: owner,
      budget: budget, stillAllowed: stillAllowed, windowOpened: windowOpened)
  }

  /// The pane a program that runs in no uniterm tab opens a new pane beside, in its own window.
  ///
  /// It is the program's most recently opened pane that is still open there. With none left, it is
  /// the window's largest pane, which is placement by size and never the user's focus.
  private static func externalAnchor(
    in controller: MainWindowController, for owner: GroupOwner
  ) throws -> NodeID {
    guard let anchor = controller.memberPanes(ofOwner: owner).last ?? controller.largestPane()
    else { throw ScriptCallError.refused("the program's window has no pane to open beside") }

    return anchor
  }

  private func openInWindow(
    _ controller: MainWindowController, beside pane: NodeID, kind: String, choice: AppletChoice,
    axis: Axis?, directory: ResolvedDirectory?, mode: PaneAccessMode, owner: GroupOwner,
    budget: ProgramBudgetSource
  ) throws -> ScriptValue {
    guard controller.paneActionsEnabled else { throw Self.waitingForAnAnswer }

    guard let split = controller.splitAxis(for: pane, requested: axis) else {
      throw ScriptCallError.refused("the program's window has no room for another pane")
    }

    guard
      let created = try windows.spend(
        .opening, for: budget,
        {
          controller.openPane(
            choice, typeID: kind, axis: split, from: pane,
            directory: directory.map { .resolved($0) }
              ?? controller.directory(of: pane).map { .held($0) },
            owner: owner, access: mode, sourceless: true)
        })
    else { throw ScriptCallError.refused("the pane did not open. The status bar says why") }

    return ids(controller, pane: created, tab: firstTab(of: created, in: controller))
  }

  /// The first pane of a program that has no window. It lands where any open with no origin pane
  /// does: beside the focused pane of the window that was key last, or in a new window when none
  /// is open, the focused pane has no room, or a sheet is up. A sheet that has just answered gets
  /// a moment to leave, so an open right after the program's approval lands beside the focus.
  ///
  /// Nothing here activates uniterm. A new window is shown in front, and it is not made key while
  /// uniterm is in the background.
  private func openFirstPane(
    kind: String, choice: AppletChoice, axis: Axis?, directory: ResolvedDirectory?,
    mode: PaneAccessMode, owner: GroupOwner, budget: ProgramBudgetSource,
    stillAllowed: @MainActor () throws -> Void,
    windowOpened: @MainActor (UInt64) -> Void
  ) async throws -> ScriptValue {
    await waitForSheetToDetach(from: windows.launchAnchorController?.window)

    try stillAllowed()

    let opened = try windows.spend(.opening, for: budget) {
      () throws(ScriptCallError) -> ScriptValue in
      try openFirst(
        kind: kind, choice: choice, axis: axis, directory: directory, mode: mode, owner: owner,
        windowOpened: windowOpened)
    }

    guard let opened else { throw ScriptCallError.refused("the pane did not open") }

    return opened
  }

  private func openFirst(
    kind: String, choice: AppletChoice, axis: Axis?, directory: ResolvedDirectory?,
    mode: PaneAccessMode, owner: GroupOwner, windowOpened: @MainActor (UInt64) -> Void
  ) throws(ScriptCallError) -> ScriptValue {
    if let anchor = windows.launchAnchor(), anchor.controller.paneActionsEnabled,
      let split = anchor.controller.splitAxis(for: anchor.pane, requested: axis),
      let created = anchor.controller.openPane(
        choice, typeID: kind, axis: split, from: anchor.pane,
        directory: directory.map { .resolved($0) }
          ?? anchor.controller.directory(of: anchor.pane).map { .held($0) },
        owner: owner, access: mode, sourceless: true)
    {
      windowOpened(anchor.controller.scriptWindowID)

      return ids(
        anchor.controller, pane: created, tab: firstTab(of: created, in: anchor.controller))
    }

    guard let programPanes = windows.programPanes else { throw Self.noWindowToOpenIn }

    let start: StartDirectory? =
      directory.map { .resolved($0) }
      ?? windows.launchAnchor().flatMap { $0.controller.focusedDirectory }.map { .held($0) }

    let applet: any Applet

    do {
      applet = try programPanes.makeApplet(choice, start)
    } catch {
      throw ScriptCallError.refused("the pane did not open: \(error.localizedDescription)")
    }

    let controller: MainWindowController

    do {
      controller = try windows.open(routing: applet, makeKey: appIsActive())
    } catch {
      applet.close()

      throw ScriptCallError.refused("the window did not open: \(error.localizedDescription)")
    }

    guard let created = controller.claimOnlyPane(typeID: kind, for: owner, access: mode) else {
      controller.window?.close()

      throw ScriptCallError.refused("the pane did not open. The status bar says why")
    }

    windowOpened(controller.scriptWindowID)

    return ids(controller, pane: created, tab: firstTab(of: created, in: controller))
  }

  /// See `RoutedOpener.waitForSheetToDetach`.
  private func waitForSheetToDetach(from window: NSWindow?) async {
    await RoutedOpener.waitForSheetToDetach(from: window, sleeper: sheetSleeper)
  }

  public func openTab(
    pane target: ScriptTarget, directory: String?, caller: ScriptCaller,
    budget: ProgramBudgetSource, stillAllowed: @MainActor () throws -> Void = {}
  ) async throws -> ScriptValue {
    var start: ResolvedDirectory?

    if let directory { start = try await checkDirectory(directory, stillAllowed: stillAllowed) }

    try stillAllowed()

    let (controller, pane, applet, _) = try resolve(target, for: caller, needing: .pane)

    guard controller.paneActionsEnabled else { throw Self.waitingForAnAnswer }

    if let refusing = applet as? any TabOpenRefusing {
      throw ScriptCallError.refused(refusing.programTabOpenRefusal)
    }

    guard let opener = applet as? any TabOpening else {
      throw ScriptCallError.refused("the pane's applet has no tabs to open")
    }

    guard opener.canOpenTab else {
      throw ScriptCallError.refused("the pane's applet cannot open another tab")
    }

    if let refusal = opener.programOpenRefusal { throw ScriptCallError.refused(refusal) }

    if directory != nil, !opener.tabsStartInDirectory {
      throw ScriptCallError.badArgument("the pane's tabs have no directory")
    }

    // A tab with no directory named starts where the selected tab is, checked off the main thread
    // before the tab opens. The pane may have changed while the check ran, so it is resolved again.
    if start == nil, opener.tabsStartInDirectory, let hint = opener.newTabHint {
      let found = await directories.resolve(hint)

      try stillAllowed()

      let (now, nowPane, nowApplet, _) = try resolve(target, for: caller, needing: .pane)

      guard now === controller, nowPane == pane, nowApplet === applet else {
        throw Self.noSuchPlace
      }

      guard controller.paneActionsEnabled else { throw Self.waitingForAnAnswer }

      // The program named no folder, so the refusal names none. It would tell the program where the
      // pane beside it is.
      switch found {
      case .start(let resolved):
        start = resolved
      case .unchecked(_, let reason):
        throw ScriptCallError.failed("The new tab's folder could not be checked. \(reason)")
      }
    }

    let groupOwner = GroupOwner(connection: caller.connection)
    let owner = AppletCaller(grant: groupOwner.description)
    let ownsGroup = controller.owner(of: pane) == groupOwner

    guard
      let tab = try windows.spend(
        .opening, for: budget,
        { opener.openTab(startingIn: start, for: owner, byGroupOwner: ownsGroup) })
    else {
      throw ScriptCallError.refused("the tab did not open")
    }

    return ids(controller, pane: pane, tab: tab)
  }

  // MARK: Opening files

  /// What a program's file open did. The reply is an outcome record either way.
  enum FileOpenOutcome {
    /// The file opened as a tab in an existing pane, or in a new pane.
    case opened(MainWindowController, pane: NodeID, tab: AppletTabID?, newPane: Bool)

    /// A question the open asked was cancelled, and nothing opened, as when a tab file lists more
    /// tabs than the threshold. The outcome is an answer, not a failure, so an older reader of
    /// failure kinds never meets it.
    case cancelled
  }

  /// Opens one file for a program, with every check before any effect.
  ///
  /// The checks run in this order: the path's form, the named pane, the path-reading power, and the
  /// budget. Then the scoped open, and the route, which needs the kind the scoped open found. Then,
  /// for a pane the open would make, pane control, browser navigation, the program's own pane, the
  /// pane's control, and room.
  ///
  /// A type whose file is read before its pane exists, such as a tab file, is read only after all
  /// of those. Its question, when it asks one, shows after the read, and its pane is made after
  /// the question. A cancelled question answers with the cancelled outcome.
  ///
  /// The scope, the caller, and the named or source pane are checked again after every wait. For a
  /// read type every power is too, and the last check follows the last wait, so nothing is made
  /// under a power that ended or beside a pane that closed.
  ///
  /// The open routes the real path of the descriptor the scoped open judged. It holds that
  /// descriptor until the tab or pane is added, and checks it against the scope and that path right
  /// before delivery.
  public func openFile(
    path: String, pane target: ScriptTarget?, caller: ScriptCaller,
    access: @escaping @MainActor () -> ReadAccess,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    declared: @escaping @MainActor () -> Set<ControllerPermission>,
    budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    let bytes = Array(path.utf8)

    guard !bytes.isEmpty, bytes.count <= ScriptProtocol.maxDirectoryBytes, !bytes.contains(0),
      bytes[0] == UInt8(ascii: "/")
    else { throw ScriptCallError.badArgument("the path must be an absolute path") }

    guard let router = windows.routedOpener else {
      throw ScriptCallError.refused("uniterm cannot open files for programs now")
    }

    let named = try target.map { try namedAnchor($0, for: caller) }

    if named == nil { _ = try window(of: caller) }

    try Self.requireReadPower(access())
    try windows.refuseIfSpent(.opening, for: budget)

    let waitingIn = try named?.anchor.controller ?? window(of: caller)
    let name = OpenApprovalText.display((path as NSString).lastPathComponent)

    // What the user was doing as the program asked, which a question that comes late is held to.
    let asked = router.context(for: nil, request: OpenRequest(isBatch: false))
    let opened = try await openInScope(
      path, for: caller, access: access(), noticedBy: router, in: waitingIn, as: name,
      stillAllowed: stillAllowed)

    try stillAllowed()

    guard let real = opened.realPath, opened.isWithin(access().scope) else {
      throw Self.unreadable
    }

    let kind: FileKind = opened.kind == .folder ? .folder : .regularFile
    let file = URL(fileURLWithPath: real, isDirectory: kind == .folder)
    let facts = FileFacts(
      kind: kind, type: opened.contentType, targetExtension: (real as NSString).pathExtension)
    let route = router.programFileRoute(file, facts: facts, into: named?.anchor)

    try stillAllowed()

    // The file the scoped open judged and opened, which is what a viewer or a preparation reads.
    let checked = opened.checkedFile
    let unopened =
      kind == .folder
      ? SourceFile(file, without: RefusedSource.folder(file)) : SourceFile(file)
    let handed = checked.map { SourceFile(file, checked: $0) } ?? unopened

    let outcome: FileOpenOutcome

    switch route {
    case .refused(let text), .ambiguous(let text):
      throw ScriptCallError.notFound(text)

    case .notCapable:
      throw ScriptCallError.notFound(
        named == nil
          ? "\(Self.quoted(file)) opens as a tab in a pane that takes it, and this program named "
            + "none. Name a pane it may control that opens the file, which find-panes finds."
          : "The pane does not open \(Self.quoted(file)) in place.")

    case .pane(_, let start):
      guard let target, let named else { throw Self.noSuchPlace }

      let (controller, pane, applet, _) = try resolve(target, for: caller, needing: .pane)

      guard controller === named.anchor.controller, pane == named.anchor.pane,
        applet === named.applet
      else { throw Self.noSuchPlace }

      guard takesScriptOpens(controller) else { throw Self.waitingForAnAnswer }

      try Self.requireStillInScope(opened, at: real, access())

      let tab = try withExtendedLifetime(opened) {
        try windows.spend(.opening, for: budget) {
          controller.addProgramTab(file, startDirectory: start, to: pane, for: owner(of: caller))
        }
      }

      guard let tab else { throw ScriptCallError.refused("the tab did not open") }

      outcome = .opened(controller, pane: pane, tab: tab, newPane: false)

    case .newPane(let typeID, let start, let type):
      let site = { [self] () throws -> NewPaneSite in
        try newPaneSite(
          for: file, typeID: typeID, router: router, caller: caller, powers: powers(),
          declared: declared())
      }

      var place = try site()
      var prepared: PreparedSource?

      // The turn a question took, which the make then spends no second time.
      var paid: PaidTurn?

      if router.prepares(typeID) {
        let recheck = { [self] () throws -> NewPaneSite in
          try stillAllowed()
          try Self.requireReadPower(access())
          try Self.requireStillInScope(opened, at: real, access())

          let now = try site()

          guard now.controller === place.controller, now.anchor == place.anchor else {
            throw Self.noSuchPlace
          }

          if paid == nil { try windows.refuseIfSpent(.opening, for: budget) }

          return now
        }

        // The route waited, so the read power and the descriptor are checked again before the
        // file is read.
        try Self.requireReadPower(access())
        try Self.requireStillInScope(opened, at: real, access())

        var source: PreparedSource

        let read = await router.noticed(name, at: real, in: place.controller) {
          await router.read(handed, type: type, typeID: typeID)
        }

        switch read {
        case .read(let prepared)?: source = prepared
        case .refused(let message)?: throw ScriptCallError.refused(message)
        case .unchecked(let reason)?: throw Self.unchecked(reason)
        case nil, .some(nil):
          try stillAllowed()

          throw Self.cancelled
        }

        place = try recheck()

        // A question takes the user's attention, so it spends the open's one turn as it shows,
        // and a cancel or a later refusal keeps it spent. Past the budget no question shows.
        // A question never comes up over a user who moved on. It waits in the banner until they
        // ask for it, and the call waits with it.
        if let question = source.question, !router.isUntouched(asked) {
          guard await router.waitForPress(about: file, in: place.controller) else {
            try stillAllowed()

            throw Self.cancelled
          }

          place = try recheck()
        }

        if let question = source.question {
          let window = place.controller.scriptWindowID

          paid = try windows.payTurn(.opening, for: budget)
          scriptOpenQuestionWindows.insert(window)

          let confirmed = await router.ask(question, about: file, over: place.controller.window)

          scriptOpenQuestionWindows.remove(window)

          guard confirmed else { return reply(for: .cancelled) }

          place = try recheck()
        }

        source = await router.complete(source, typeID: typeID)
        place = try recheck()
        prepared = source
      }

      try Self.requireStillInScope(opened, at: real, access())

      let (controller, anchor, axis) = (place.controller, place.anchor, place.axis)

      let make = { [self] () throws(ScriptCallError) -> NodeID? in
        let applet: any Applet

        do {
          if let prepared {
            applet = try router.makeApplet(
              prepared: prepared, for: file, typeID: typeID, startDirectory: start)
          } else {
            applet = try router.makeApplet(for: handed, typeID: typeID, startDirectory: start)
          }
        } catch {
          throw ScriptCallError.refused("the pane did not open: \(error.localizedDescription)")
        }

        return controller.placeOwned(
          applet, typeID: typeID, axis: axis, from: anchor, owner: owner(of: caller),
          access: .disconnected, sourceless: caller.isExternal)
      }

      let created = try withExtendedLifetime(opened) {
        paid == nil ? try windows.spend(.opening, for: budget, make) : try make()
      }

      guard let created else { throw ScriptCallError.refused("the pane did not open") }

      outcome = .opened(
        controller, pane: created, tab: firstTab(of: created, in: controller), newPane: true)
    }

    return reply(for: outcome)
  }

  /// Where a program's new pane for a file goes, and the axis it splits.
  private struct NewPaneSite {
    let controller: MainWindowController
    let anchor: NodeID
    let axis: Axis
  }

  /// Checks what a new pane for a file needs, in order: pane control, browser navigation for a
  /// pane that loads a page, the program's own pane, a window with no question up, the pane's
  /// control, and room. It reads the powers and the tree as they are now, so a recheck after a
  /// wait calls it again.
  private func newPaneSite(
    for file: URL, typeID: String, router: RoutedOpener, caller: ScriptCaller,
    powers held: Set<ControllerPermission>, declared: Set<ControllerPermission>
  ) throws -> NewPaneSite {
    guard held.contains(.paneControl) else {
      throw ScriptCallError.notFound(
        Self.noPaneOpens(file) + " "
          + Self.lacking(.paneControl, declared: declared, to: "make a pane for it"))
    }

    if router.loadsPages(typeID), !held.contains(.browserNavigation) {
      throw ScriptCallError.refused(
        "A pane for \(Self.quoted(file)) loads a page. "
          + Self.lacking(.browserNavigation, declared: declared, to: "make one"))
    }

    let (controller, anchor) = try madePaneAnchor(for: caller)

    guard takesScriptOpens(controller) else { throw Self.waitingForAnAnswer }

    guard
      AppletTypeDeclaration.supportedControl(forType: typeID, in: controller.appletTypes)
        .contains(ControlCombination(access: .disconnected, driver: .none))
    else {
      throw ScriptCallError.refused("A \(typeID) pane does not support disconnected control.")
    }

    guard let axis = controller.splitAxis(for: anchor, requested: nil) else {
      throw ScriptCallError.refused(
        "There is no room beside this program's pane for a new pane, so nothing opened.")
    }

    return NewPaneSite(controller: controller, anchor: anchor, axis: axis)
  }

  /// True when a program's file open may land in the window: no sheet is attached, and no question
  /// a program's open raised is up there. The second holds while the question is being shown, before
  /// its sheet attaches, so one window never asks two of them.
  private func takesScriptOpens(_ controller: MainWindowController) -> Bool {
    controller.paneActionsEnabled && !scriptOpenQuestionWindows.contains(controller.scriptWindowID)
  }

  /// The record a file open answers with: its outcome, and for an open that opened, the identities
  /// of the pane and tab, and whether the pane is new.
  func reply(for outcome: FileOpenOutcome) -> ScriptValue {
    switch outcome {
    case .cancelled:
      return .record(["outcome": .string("cancelled")])

    case .opened(let controller, let pane, let tab, let newPane):
      var fields = idFields(controller, pane: pane, tab: tab)

      fields["outcome"] = .string("opened")

      if newPane { fields["new-pane"] = .bool(true) }

      return .record(fields)
    }
  }

  /// The pane a file open names, as it stood when the open began.
  private func namedAnchor(_ target: ScriptTarget, for caller: ScriptCaller) throws -> (
    anchor: RouteAnchor, applet: any Applet
  ) {
    let (controller, pane, applet, _) = try resolve(target, for: caller, needing: .pane)

    return (RouteAnchor(controller: controller, pane: pane), applet)
  }

  /// The pane a file open's new pane goes beside, read now.
  ///
  /// A program in a tab opens beside its own pane, which it must be able to address.
  ///
  /// A program that runs in no uniterm tab opens where its `open-pane` in its own window opens. A
  /// program with no window is told to open a pane first.
  ///
  /// Neither ever takes the user's focus.
  private func madePaneAnchor(for caller: ScriptCaller) throws -> (MainWindowController, NodeID) {
    let controller = try window(of: caller)

    if let pane = caller.pane {
      let (reached, source, _, _) = try reach(
        pane, tab: nil, in: controller, for: caller, needing: .pane)

      return (reached, source)
    }

    return (controller, try Self.externalAnchor(in: controller, for: owner(of: caller)))
  }

  /// Opens the path inside the caller's scope, through the lookup helpers, under the caller's share
  /// of walks. A path outside the scope gets the one uniform answer. One that takes long waits in
  /// the window's banner, where the user can cancel it.
  private func openInScope(
    _ path: String, for caller: ScriptCaller, access: ReadAccess, noticedBy router: RoutedOpener,
    in controller: MainWindowController, as name: String,
    stillAllowed: @MainActor () throws -> Void
  ) async throws -> OpenedPath {
    let opened = await router.noticed(name, at: path, in: controller) { [self] in
      await walk([("path", path)], for: caller.connection, in: access)
    }

    guard let opened else {
      try stillAllowed()

      throw Self.cancelled
    }

    switch opened["path"] {
    case .success(let opened)?:
      return opened

    case .failure(let error)?:
      let refusal = ControlDispatcher.refusal(for: error)

      throw ScriptCallError(Self.kind(of: refusal.code), refusal.message)

    case nil:
      throw Self.unreadable
    }
  }

  private static let unreadable = ScriptCallError.refused(ControlDispatcher.unreadable.message)
  private static let cancelled = ScriptCallError.refused("The open was cancelled.")

  /// A file a preparation could not look at again.
  private static func unchecked(_ reason: String) -> ScriptCallError {
    let refusal = ControlDispatcher.refusal(for: .unchecked(reason))

    return ScriptCallError(kind(of: refusal.code), refusal.message)
  }

  /// Refuses a caller that holds no path-reading power, by the power's name. The caller knows its
  /// own grant, so the answer says nothing about any path.
  static func requireReadPower(_ access: ReadAccess) throws {
    guard access.scope == nil else { return }

    if access.isDeclaredButNotGranted {
      throw ScriptCallError.refused(
        "This run declared path-read, and it does not stand for this run, as when the user allowed "
          + "the run once. Allow for This Run or trust it, and run it again, to open files.")
    }

    throw ScriptCallError.refused(
      "This program holds no path-read power, so it cannot open files. A script file declares "
        + "{:kind :path-read :directories [...]}, and the user must allow it.")
  }

  /// Refuses a delivery the scope check no longer covers.
  ///
  /// The descriptor must still lie in the scope that holds now, so a grant that ended or a file
  /// moved out of the scope while the open waited is refused.
  ///
  /// Its real path must still be `real`, the path the open delivers. A file renamed inside the
  /// scope, with a link to somewhere else put in its old place, would pass the first check while
  /// the viewer follows the link.
  private static func requireStillInScope(
    _ opened: OpenedPath, at real: String, _ access: ReadAccess
  ) throws {
    guard opened.isWithin(access.scope), opened.realPath == real else { throw unreadable }
  }

  /// Names a power the caller lacks, and says whether it declared it.
  private static func lacking(
    _ power: ControllerPermission, declared: Set<ControllerPermission>, to verb: String
  ) -> String {
    declared.contains(power)
      ? "This run declared \(power.kindName), and it does not stand for this run, so it may not "
        + "\(verb)."
      : "This program did not declare \(power.kindName), so it may not \(verb)."
  }

  private static func noPaneOpens(_ file: URL) -> String {
    "No pane this program may address opens \(quoted(file))."
  }

  private static func quoted(_ file: URL) -> String {
    "\u{201C}\(file.lastPathComponent)\u{201D}"
  }

  /// True while the reference names an open window and pane, and tab when it has one. It checks no
  /// authority, since the host asks it only about places it holds files for.
  public func isOpen(_ pane: ScriptPaneReference) -> Bool {
    guard let (_, _, applet) = try? locate(pane) else { return false }

    guard let text = pane.tab else { return true }

    return AppletTabID(reply: text).map(applet.publishedTabs.contains) ?? false
  }

  // MARK: Sending

  public func prepareSend(to target: ScriptTarget, caller: ScriptCaller) throws
    -> ScriptPaneReference
  {
    let sent = try sendTarget(target, caller: caller)

    return ScriptPaneReference(
      window: sent.controller.scriptWindowID, pane: sent.pane.rawValue, tab: sent.tab.replyText)
  }

  public func send(to target: ScriptTarget, file: URL, caller: ScriptCaller) throws
    -> ScriptSend
  {
    let sent = try sendTarget(target, caller: caller)
    let load: AsideLoad

    // A program's content wins over a choice the user made that is still waiting. A viewer that adds
    // a tab for each open never uses the swap, so a send must not touch its waiting opens.
    if !(sent.applet is any TabAdding) { sent.source.sourceSwap.cancel() }

    do {
      load = try sent.source.replaceSource(
        withSent: file, startDirectory: sent.applet.currentDirectory ?? NSHomeDirectory(),
        intoTab: sent.tab)
    } catch {
      throw ScriptCallError.failed(
        "the pane could not open the content: \(error.localizedDescription)")
    }

    return ScriptSend(reply: ids(sent.controller, pane: sent.pane, tab: sent.tab), load: load)
  }

  /// The pane's applet and the way it takes content. An applet that owns its input is refused
  /// before anything else, even when it could also take a source.
  private func sendTarget(_ reference: ScriptTarget, caller: ScriptCaller) throws -> (
    controller: MainWindowController, pane: NodeID, applet: any Applet, tab: AppletTabID,
    source: any SourceReplacing
  ) {
    let (controller, pane, applet, tab) = try resolve(reference, for: caller, needing: .command)

    guard controller.paneActionsEnabled else { throw Self.waitingForAnAnswer }

    guard !(applet is any InputOwning) else {
      throw ScriptCallError.refused(
        "a program owns this pane's input, so content cannot be sent to it")
    }

    guard let target = applet as? any SourceReplacing else {
      throw ScriptCallError.refused("this pane's applet cannot show sent content")
    }

    guard let tab else {
      guard !(applet is any TabAddressing) else {
        throw ScriptCallError.badArgument(
          "This pane's applet has tabs, so the send names one. Find a tab with find-tabs.")
      }

      return (controller, pane, applet, applet.publishedTabs.selected, target)
    }

    return (controller, pane, applet, tab, target)
  }

  // MARK: Applet commands

  /// Arguments that are not JSON are refused before anything else, since they say nothing about
  /// any pane. Then the caller's authority over the target is checked, and the window's shared
  /// dispatch checks the applet type, the schema version, the command, and its arguments.
  /// Delivery checks the caller's authority again, that the target still names the same pane and
  /// applet, and that the pane's control generation has not changed.
  ///
  /// An applet may answer later, with a pending reply. The call then waits without holding the
  /// main thread, and the same authority check runs before the reply reaches the script. The
  /// window fails the call when a revocation, the run's end, a disconnect, or the pane's close
  /// takes the authority away.
  ///
  /// The authority check outlives the call when an applet keeps a grant of slide images with its
  /// content, so it holds the window, the pane, and the applet weakly. A strong hold would make a
  /// loop from the window through the pane to the applet and back. Liveness rests on this check and
  /// the caller's standing folder only. The command needs pane control and nothing more.
  public func sendCommand(
    to target: ScriptTarget, appletType: String, schemaVersion: ScriptSchemaVersion,
    command: String,
    arguments: String, caller: ScriptCaller,
    access: @escaping @MainActor () -> ReadAccess = { .none },
    powers: @escaping @MainActor () -> Set<ControllerPermission> = { [] },
    standing: (@MainActor () -> Set<ControllerPermission>)? = nil,
    inputFolder: @escaping @MainActor () -> InputFolderScope? = { nil },
    budget: ProgramBudgetSource,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    let parsed: JSONValue

    do {
      parsed = try JSONDecoder().decode(JSONValue.self, from: Data(arguments.utf8))
    } catch {
      throw ScriptCallError.badArgument("the arguments are not a JSON object")
    }

    let (controller, pane, applet, tab) = try resolve(target, for: caller, needing: .command)

    if let handler = applet as? any AppletCommandHandling,
      let refusal = handler.commandSchema.targetRefusal(for: command, in: applet, tab: tab)
    {
      throw ScriptCallError.badArgument(refusal)
    }

    // A disconnect followed by a new enable issues new generations, so work queued under the
    // first grant of control never runs under the second.
    let generation = controller.control(of: pane).generation

    let submission = AppletCommandSubmission(
      appletType: appletType,
      schemaVersion: AppletSchemaVersion(Int(schemaVersion.major), Int(schemaVersion.minor)),
      name: command, arguments: parsed)

    let findsImages = windows.imageFolderLookup
    let paths = controller.dispatcher.pathArguments(of: submission, for: applet)
    let opened = try await open(
      paths, for: caller, in: access(), noticedIn: controller, stillAllowed: stillAllowed)
    let grant = Self.grant(of: caller)

    let result = await withCheckedContinuation { continuation in
      controller.dispatcher.submitCarryingBytes(
        submission, to: applet,
        authority: { [weak self, weak controller, weak applet] in
          guard let self else { return AppletCommandError(.refused, "uniterm is quitting") }

          guard let controller, let applet else {
            return AppletCommandError(.notFound, Self.noSuchPlace.text)
          }

          do {
            try stillAllowed()

            let (now, nowPane, nowApplet, nowTab) = try resolve(
              target, for: caller, needing: .command)

            guard now === controller, nowPane == pane, nowApplet === applet, nowTab == tab else {
              return AppletCommandError(.notFound, Self.noSuchPlace.text)
            }

            guard controller.control(of: pane).generation == generation else {
              return AppletCommandError(
                .refused, "the pane's control changed after the command was sent")
            }

            return nil
          } catch let error as ScriptCallError {
            return AppletCommandError(error.kind == .notFound ? .notFound : .refused, error.text)
          } catch {
            return AppletCommandError(.refused, "\(error)")
          }
        },
        reads: CommandReads(opened: opened, access: access),
        caller: { [weak controller] in
          CommandCaller(
            identity: grant, permissions: Self.appletPermissions(powers()),
            standing: standing.map { Self.appletPermissions($0()) },
            inputFolder: inputFolder().map {
              Self.appletInputFolder($0, finding: findsImages)
            },
            budget: budget,
            ownsPaneGroup: controller?.owner(of: pane) == GroupOwner(connection: caller.connection))
        },
        tab: tab,
        answer: { continuation.resume(returning: $0) })
    }

    switch result {
    case .success(let reply):
      return try Self.scriptValue(
        AppletReply(
          controller.referencingPlaces(in: reply.value, pane: pane), bytes: reply.bytes),
        depth: 0)

    case .failure(let error):
      throw ScriptCallError(Self.kind(of: error.code), error.message)
    }
  }

  // MARK: Captures

  /// What a capture of the pane or tab a place names needs, resolved for the caller. The caller must
  /// reach the pane. The tab's scope is not asked here: the applet asks it, and refuses with
  /// `outside-tab-scope`, so a tab the caller may not capture answers by name. A pane capture names
  /// a pane and no tab. A tab or full-page capture names a tab, or the tab the program runs in.
  private func captureTarget(
    _ kind: ScriptCaptureTarget, _ target: ScriptTarget, caller: ScriptCaller
  ) throws -> (MainWindowController, NodeID, any Applet, AppletTabID?) {
    let controller = try window(of: caller)

    switch target {
    case .ownWindow:
      throw ScriptCallError.refused(
        "The own-window target names where a new pane opens, so only open-pane takes it.")

    case .ownTab:
      guard kind != .pane else {
        throw ScriptCallError.badArgument(
          "A pane capture names a pane. Find the pane with find-panes.")
      }

      guard let pane = caller.pane, let tab = captureCaller(for: caller).sourceTab else {
        throw Self.noOwnTab
      }

      let (_, _, applet, _) = try reach(pane, tab: nil, in: controller, for: caller, needing: .pane)

      guard applet.publishedTabs.contains(tab) else { throw Self.noSuchPlace }

      return (controller, pane, applet, tab)

    case .place(let text):
      guard let place = identities.place(of: text) else { throw Self.noSuchPlace }

      switch place {
      case .window(let window):
        guard window == caller.window else { throw Self.noSuchPlace }

        throw ScriptCallError.badArgument(
          "The identity names a window. A capture takes a pane, or a tab.")

      case .pane(let window, let pane):
        guard window == caller.window else { throw Self.noSuchPlace }

        let (_, _, applet, _) = try reach(
          pane, tab: nil, in: controller, for: caller, needing: .pane)

        guard kind == .pane else {
          throw ScriptCallError.badArgument(
            "A tab or full-page capture names a tab. Find one with find-tabs.")
        }

        return (controller, pane, applet, nil)

      case .tab(let window, let pane, let tab):
        guard window == caller.window else { throw Self.noSuchPlace }

        let (_, _, applet, _) = try reach(
          pane, tab: nil, in: controller, for: caller, needing: .pane)

        guard kind != .pane else {
          throw ScriptCallError.badArgument(
            "A pane capture names a pane, and no tab. Find the pane with find-panes.")
        }

        guard applet.publishedTabs.contains(tab) else { throw Self.noSuchPlace }

        return (controller, pane, applet, tab)
      }
    }
  }

  private static func captureTarget(of kind: ScriptCaptureTarget) -> CaptureTarget {
    switch kind {
    case .tab: return .tab
    case .pane: return .pane
    case .fullPage: return .fullPage
    }
  }

  private static func callError(_ failure: ProgramCaptureFailure) -> ScriptCallError {
    let kind: ScriptFailureKind

    switch failure.kind {
    case .refused: kind = .refused
    case .notFound: kind = .notFound
    case .failed: kind = .failed
    case .busy: kind = .busy
    case .ended: kind = .ended
    }

    guard let reason = failure.reason else { return ScriptCallError(kind, failure.text) }

    return ScriptCallError(kind, "\(reason.rawValue): \(failure.text)")
  }

  /// A capture's power, by the permission the caller holds at the running build's edition.
  private static func holdsCapture(_ powers: Set<ControllerPermission>) -> Bool {
    appletPermissions(powers).contains(.paneCapture)
  }

  static let captureNeedsPower = ScriptCallError.refused(
    "A capture needs the pane-capture permission. The controller must declare it, and the user "
      + "must have approved it.")

  public func capture(
    of kind: ScriptCaptureTarget, place: ScriptTarget, caller: ScriptCaller,
    source statusSource: ScriptSourceRequest,
    access: @escaping @MainActor () -> ReadAccess,
    powers: @escaping @MainActor () -> Set<ControllerPermission>,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    guard Self.holdsCapture(powers()) else { throw Self.captureNeedsPower }

    let (controller, pane, applet, tab) = try captureTarget(kind, place, caller: caller)
    let generation = controller.control(of: pane).generation
    let source = captureCaller(for: caller)

    let capturer = CaptureCaller(
      identity: source.identity, sourceTab: source.sourceTab, access: access())

    let recheck: @MainActor () -> ProgramCaptureFailure? = { [weak self] in
      guard let self else { return ProgramCaptureFailure(.refused, "uniterm is quitting") }

      do {
        try stillAllowed()

        guard Self.holdsCapture(powers()) else { throw Self.captureNeedsPower }

        let (now, nowPane, nowApplet, nowTab) = try captureTarget(kind, place, caller: caller)

        guard now === controller, nowPane == pane, nowApplet === applet, nowTab == tab else {
          throw Self.noSuchPlace
        }

        guard controller.control(of: pane).generation == generation else {
          throw ScriptCallError.refused("the pane's control changed after the capture was sent")
        }

        return nil
      } catch let error as ScriptCallError {
        let kind: ProgramCaptureFailure.Kind

        switch error.kind {
        case .notFound: kind = .notFound
        case .busy: kind = .busy
        case .ended: kind = .ended
        case .failed: kind = .failed
        default: kind = .refused
        }

        return ProgramCaptureFailure(kind, error.text)
      } catch {
        return ProgramCaptureFailure(.refused, "\(error)")
      }
    }

    let outcome = await withCheckedContinuation { continuation in
      controller.captureForProgram(
        pane: pane, tab: tab, target: Self.captureTarget(of: kind), caller: capturer,
        requester: owner(of: caller), source: .script(statusSource), stillAllowed: recheck,
        completion: { continuation.resume(returning: $0) })
    }

    switch outcome {
    case .failure(let failure):
      throw Self.callError(failure)

    case .success(let result):
      return .record([
        "handle": .string(result.handle), "size": .integer(UInt64(result.size)),
        "clamped": .bool(result.clamped), "scale": .number(result.scale),
      ])
    }
  }

  public func readCapture(handle: String, offset: UInt64, caller: ScriptCaller) throws
    -> ScriptValue
  {
    let controller = try window(of: caller)

    do {
      switch try controller.programCaptures.read(
        handle, by: Self.grant(of: caller), offset: Int(clamping: offset))
      {
      case .pending:
        return .record(["pending": .bool(true)])

      case .failed(let error):
        var message = "the result was refused"

        if case .object(let fields) = error, case .string(let text)? = fields["message"] {
          message = text
        }

        throw ScriptCallError.failed(Self.reported(message))

      case .chunk(let data, let offset):
        return .record(["data": .bytes(data), "offset": .integer(UInt64(offset))])
      }
    } catch let error as AppletCommandError {
      throw ScriptCallError(Self.kind(of: error.code), error.message)
    }
  }

  public func discardCapture(handle: String, caller: ScriptCaller) throws -> ScriptValue {
    let controller = try window(of: caller)

    do {
      try controller.programCaptures.discard(handle, by: Self.grant(of: caller))
    } catch {
      throw ScriptCallError(Self.kind(of: error.code), error.message)
    }

    return .null
  }

  // MARK: Layout requests

  /// Runs the window's layout request for a script. `MainWindowController.requestLayout` holds the
  /// staging and publication rules.
  ///
  /// The anchor and every placed pane must be ones the caller may address. Each authority check
  /// runs the host's `stillAllowed` and resolves them again. The group is the caller connection's,
  /// and the reply has one reference for each leaf of the layout, in order.
  public func requestLayout(
    anchor target: ScriptTarget, layout: String, caller: ScriptCaller,
    powers: @escaping @MainActor () -> Set<ControllerPermission> = { [] },
    budget: ProgramBudgetSource, stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    let (controller, anchor, _, _) = try resolve(target, for: caller, needing: .pane)
    let request = try LayoutRequest.parse(
      layout, window: controller.scriptWindowID, declarations: controller.appletTypes,
      identities: identities)

    let panes = try await controller.requestLayout(
      request, anchor: anchor, owner: GroupOwner(connection: caller.connection), budget: budget,
      authorize: { [self] in
        try stillAllowed()

        if request.needsBrowserNavigation, !powers().contains(.browserNavigation) {
          throw ScriptCallError.refused(LayoutRequest.navigationRefusal)
        }

        let (now, nowAnchor, _, _) = try resolve(target, for: caller, needing: .pane)

        guard now === controller, nowAnchor == anchor else { throw Self.noSuchPlace }

        try controller.checkPlacedPanes(of: request) { pane in
          (controller.scriptWindowID == caller.window && pane == caller.pane)
            || owns(pane, caller, in: controller)
        }
      })

    return .record([
      "window-id": .string(identities.window(controller.scriptWindowID)),
      "panes": .array(
        panes.map { ids(controller, pane: $0, tab: firstTab(of: $0, in: controller)) }),
    ])
  }

  /// Asks to adopt the restored group on the caller's own pane. `MainWindowController` holds the
  /// rules. An external caller has no pane of its own, so it is refused before any lookup, in the
  /// words every call of its kind uses, and the words read the same whether or not a group exists.
  public func adoptGroup(
    caller: ScriptCaller, access: @escaping @MainActor () -> ReadAccess,
    stillAllowed: @escaping @MainActor () throws -> Void
  ) async throws -> ScriptValue {
    guard case .tab(_, let source, _) = caller.source else {
      throw caller.window == nil ? ScriptCallError.openAPaneFirst : Self.noPaneOpen
    }

    let controller = try window(of: caller)

    let outcome = try await controller.adoptRestoredGroup(
      connection: caller.connection, source: source, stillAllowed: stillAllowed)

    switch outcome {
    case .noneWaiting: return .record(["outcome": .string("none-waiting")])
    case .cannotAdopt: return .record(["outcome": .string("cannot-adopt")])
    case .denied: return .record(["outcome": .string("denied")])
    case .deniedEarlier: return .record(["outcome": .string("denied-earlier")])
    case .withdrawn: return .record(["outcome": .string("withdrawn")])

    case .allowed(let panes):
      let readAccess = access()

      let members = panes.compactMap { pane -> ScriptValue? in
        guard let applet = controller.paneArea.applet(for: pane) else { return nil }

        let shown = ListPanesProjection.shown(applet, access: readAccess)

        guard
          let snapshot = controller.snapshot(
            of: pane, reading: ListPanesProjection.memberFields(shown: shown))
        else { return nil }

        return ListPanesProjection.memberRecord(snapshot, shown: shown, identities: identities)
      }

      return .record(["outcome": .string("allowed"), "members": .array(members)])
    }
  }

  /// Opens the paths a command names. One that takes long waits in the window's banner under the
  /// first path's name, where the user can cancel the command.
  private func open(
    _ paths: [(name: String, path: String)], for caller: ScriptCaller, in access: ReadAccess,
    noticedIn controller: MainWindowController,
    stillAllowed: @MainActor () throws -> Void
  ) async throws -> [String: Result<OpenedPath, ScopedOpenError>] {
    guard let router = windows.routedOpener, let first = paths.first else {
      return await walk(paths, for: caller.connection, in: access)
    }

    let name = OpenApprovalText.display((first.path as NSString).lastPathComponent)
    let opened = await router.noticed(name, at: first.path, in: controller) { [self] in
      await walk(paths, for: caller.connection, in: access)
    }

    guard let opened else {
      try stillAllowed()

      throw ScriptCallError.refused("The command was cancelled.")
    }

    return opened
  }

  /// Opens the paths a command names for one connection, unless that connection already has its
  /// share of walks running. The slot is held until the walk returns, so one that waits on a drive
  /// keeps its slot, and a connection cannot keep asking about that drive without bound.
  private func walk(
    _ paths: [(name: String, path: String)], for connection: UInt64, in access: ReadAccess
  ) async -> [String: Result<OpenedPath, ScopedOpenError>] {
    guard !paths.isEmpty else { return [:] }

    guard walksRunning[connection, default: 0] < maxWalksPerCaller else {
      return Dictionary(
        uniqueKeysWithValues: paths.map { ($0.name, .failure(.unchecked(Self.tooManyWalks))) })
    }

    walksRunning[connection, default: 0] += 1

    let opened = await Self.open(paths, in: access, using: scopedOpener)

    walksRunning[connection, default: 1] -= 1

    if walksRunning[connection] == 0 { walksRunning[connection] = nil }

    return opened
  }

  /// Opens each path a command names, inside `scope`, off the main actor. A caller with no scope
  /// opens nothing and touches no disk. Every path then fails the same way, whatever it names.
  @concurrent
  nonisolated static func open(
    _ paths: [(name: String, path: String)], in access: ReadAccess, using opener: ScopedOpener
  ) async -> [String: Result<OpenedPath, ScopedOpenError>] {
    var opened: [String: Result<OpenedPath, ScopedOpenError>] = [:]

    for (name, path) in paths {
      guard let scope = access.scope else {
        opened[name] = .failure(access.isDeclaredButNotGranted ? .notGranted : .unavailable)
        continue
      }

      opened[name] = await opener(path, scope)
    }

    return opened
  }

  private static func kind(of code: AppletCommandError.Code) -> ScriptFailureKind {
    switch code {
    case .unknownCommand, .badArgument: return .badArgument
    case .unsupportedApplet, .unsupportedVersion, .unsupportedCapability: return .unsupported
    case .refused, .permissionMissing, .notOwned: return .refused
    case .busy: return .busy
    case .rateLimited: return .rateLimited
    case .notFound: return .notFound
    case .failed: return .failed
    case .ended: return .ended
    }
  }

  /// The grant a connection's commands act under. Ownership an applet keeps for a caller keys on
  /// it. A group the connection owns carries the same description as its owner, so an applet told
  /// of the grant's end by owner finds the same value.
  static func grant(of caller: ScriptCaller) -> AppletCaller {
    AppletCaller(grant: GroupOwner(connection: caller.connection).description)
  }

  /// A run's input folder as a command is handed it: read at its real folder, or by the written
  /// one through the links the run follows. A run holds no links to a folder it could not check.
  static func appletInputFolder(
    _ scope: InputFolderScope, finding lookup: @escaping ImageFolderLookup
  ) -> AppletInputFolder {
    AppletInputFolder(
      folder: scope.realFolder, written: scope.folder,
      hold: scope.followed,
      leadsUnconfirmed: scope.canonical == nil && scope.followed?.links.isEmpty != true,
      comparison: scope.comparison,
      protected: .current, lookup: lookup)
  }

  /// The browser powers among the permissions a caller holds, by the permission's name.
  ///
  /// A permission held at an edition other than the running build's holds no power, since the
  /// build's meaning for the kind is what grants a command. A kind whose sheet says this build
  /// grants nothing holds none either.
  static func appletPermissions(_ held: Set<ControllerPermission>) -> Set<AppletCommandPermission> {
    Set(
      held.compactMap { permission in
        guard
          permission.edition
            == ControllerPermissionEditions.current.edition(of: permission.kindName),
          !ControllerPermissionEditions.grantingNothing.contains(permission.kindName)
        else { return nil }

        return AppletCommandPermission(rawValue: permission.kindName)
      })
  }

  /// The controller permission that grants a command's power.
  static func controllerPermission(for power: AppletCommandPermission) -> ControllerPermission {
    switch power {
    case .browserNavigation: return .browserNavigation
    case .browserRead: return .browserRead
    case .browserScript: return .browserScript
    case .browserInput: return .browserInput
    case .browserCookies: return .browserCookies
    case .paneCapture: return .paneCapture
    case .browserNetworkRead: return .browserNetworkRead
    case .browserEmulation: return .browserEmulation
    case .browserConsole: return .browserConsole
    case .browserNetworkControl: return .browserNetworkControl
    case .browserDebug: return .browserDebug
    case .browserInspectorRaw: return .browserInspectorRaw
    }
  }

  /// What the window knows of the tab a session root belongs to in a pane: its title as the applet
  /// reports it, and the connection that owns it when a program opened it.
  public func tabFacts(ofSessionRoot root: ProcessIdentity, window: UInt64, pane: NodeID)
    -> ScriptTabFacts
  {
    guard let controller = windows.controller(forScriptWindow: window),
      let tab = controller.sourceTab(ofSessionRoot: root, in: pane),
      let applet = controller.paneArea.applet(for: pane)
    else { return ScriptTabFacts() }

    let title = applet.publishedTabs.title(of: tab)

    // A pane a program opened without remote control owns no tab, and its group still names the
    // program. Either way the program owns what runs in the pane.
    let owner =
      (applet as? any TabOwning)?.tabOwner(of: tab).flatMap(Self.connection(of:))
      ?? controller.owner(of: pane)?.connection

    return ScriptTabFacts(title: title.map(Self.reported), owner: owner)
  }

  /// The connection a grant names, such as the one a tab's owner is recorded under.
  static func connection(of caller: AppletCaller) -> UInt64? {
    let prefix = GroupOwner(connection: 0).description.dropLast()

    guard caller.grant.hasPrefix(prefix) else { return nil }

    return UInt64(caller.grant.dropFirst(prefix.count))
  }

  /// The caller as a capture sees it: the grant it acts under, and the tab it acts for. A tab
  /// source acts for the tab its session started in. An external program has none, so its tab scope
  /// is only the tabs it opened.
  func captureCaller(for caller: ScriptCaller) -> CaptureCaller {
    let identity = Self.grant(of: caller)

    guard case .tab(let window, let pane, let root) = caller.source, let root,
      let controller = windows.controller(forScriptWindow: window)
    else { return CaptureCaller(identity: identity) }

    return CaptureCaller(
      identity: identity, sourceTab: controller.sourceTab(ofSessionRoot: root, in: pane))
  }

  public func extraPower(for call: ScriptCall, caller: ScriptCaller) -> ControllerPermission? {
    switch call {
    case .sendCommand(let target, _, _, let command, _):
      guard let (_, _, applet, _) = try? resolve(target, for: caller, needing: .command),
        let handler = applet as? any AppletCommandHandling,
        let power = handler.commandSchema.command(named: command)?.permission
      else { return nil }

      return Self.controllerPermission(for: power)

    case .capture:
      return .paneCapture

    case .requestLayout(_, let layout), .openWindow(let layout):
      guard let controller = try? window(of: caller),
        let request = try? LayoutRequest.parse(
          layout, window: controller.scriptWindowID, declarations: controller.appletTypes,
          identities: identities),
        request.needsBrowserNavigation
      else { return nil }

      return .browserNavigation

    default:
      return nil
    }
  }

  /// An applet's reply as a script value. Each byte field of the reply becomes a byte string
  /// beside the reply's other fields.
  static func scriptValue(_ reply: AppletReply, depth: Int) throws -> ScriptValue {
    guard !reply.bytes.isEmpty else { return try scriptValue(reply.value, depth: depth) }

    guard case .record(var fields) = try scriptValue(reply.value, depth: depth) else {
      throw ScriptCallError(.replyLost, "the command ran, but its reply could not carry bytes")
    }

    for (name, data) in reply.bytes { fields[name] = .bytes(data) }

    guard fields.count <= ScriptValue.maxRecordFields else {
      throw ScriptCallError(
        .replyLost, "the command ran, but its reply has too many fields for a script")
    }

    return .record(fields)
  }

  /// An applet's reply as a script value. A whole number that a Janet number holds exactly stays
  /// an integer, and any other finite number is a double. The command has run by now, so a reply
  /// a script cannot hold is reported as a lost reply, never as a refusal.
  static func scriptValue(_ value: JSONValue, depth: Int) throws -> ScriptValue {
    guard depth <= ScriptValue.maxDepth else {
      throw ScriptCallError(
        .replyLost, "the command ran, but its reply nests too deeply for a script")
    }

    switch value {
    case .null: return .null
    case .bool(let flag): return .bool(flag)
    case .string(let text): return .string(text)

    case .number(let number):
      guard number.isFinite else {
        throw ScriptCallError(.replyLost, "the command ran, but its reply holds a bad number")
      }

      if number >= 0, number == number.rounded(), number <= Double(ScriptProtocol.maxID) {
        return .integer(UInt64(number))
      }

      return .number(number)

    case .array(let values):
      return .array(try values.map { try scriptValue($0, depth: depth + 1) })

    case .object(let fields):
      guard fields.count <= ScriptValue.maxRecordFields else {
        throw ScriptCallError(
          .replyLost, "the command ran, but its reply has too many fields for a script")
      }

      return .record(try fields.mapValues { try scriptValue($0, depth: depth + 1) })
    }
  }

  // MARK: Authority

  /// What a caller whose own pane is disconnected is told. It names the local action, so the user
  /// knows what to do, and opens nothing.
  static let disconnectedSource = ScriptCallError.refused(
    "This program's pane is disconnected, so it cannot control panes. To allow it, choose "
      + "Enable Remote Control from the pane's control badge or the File menu.")

  /// The answer for a window, a pane, or a tab that is not open, and for one the caller may not
  /// reach. Both get this one error, so a caller cannot probe which places the user has open.
  static let noSuchPlace = ScriptCallError.notFound(
    "No place with that identity is open, or this program may not reach it.")

  /// What a program with no source tab is told when it names its own tab.
  static let noOwnTab = ScriptCallError.refused(
    "This program runs in no tab it can name. Find a tab to name with find-tabs.")

  /// What an external program is told when it has no pane open in its window.
  static let noPaneOpen = ScriptCallError.refused(
    "This program has no pane open in its window. Open one with open-pane in its own window.")

  /// What an external program is told when its window has closed.
  static let sourceEnded = ScriptCallError.refused(
    "The window this program opened its panes in has closed, which ended its source. It must "
      + "reconnect.")

  /// What a program that has no pane is told when it names one to open beside.
  static let namesOwnPane = ScriptCallError.refused(
    "This program runs in no uniterm tab, so it has no pane of its own to open beside. Name its "
      + "own window instead, with the own-window target.")

  private func owner(of caller: ScriptCaller) -> GroupOwner {
    GroupOwner(connection: caller.connection)
  }

  /// The window of the caller's source. A tab source needs its pane to be open there. An external
  /// source has a window once its first pane opened, and none before, so a call that needs a
  /// window is refused until then.
  private func window(of caller: ScriptCaller) throws -> MainWindowController {
    switch caller.source {
    case .tab(let window, let pane, _):
      guard let controller = windows.controller(forScriptWindow: window),
        controller.contains(pane: pane)
      else { throw Self.noSuchPlace }

      return controller

    case .external(let window):
      guard let window else { throw ScriptCallError.openAPaneFirst }

      guard let controller = windows.controller(forScriptWindow: window) else {
        throw Self.sourceEnded
      }

      return controller
    }
  }

  /// An opened window belongs only to the still-bound connection that opened it.
  private func reachableWindow(_ id: UInt64, for caller: ScriptCaller) -> MainWindowController? {
    guard let source = try? window(of: caller) else { return nil }

    if id == source.scriptWindowID { return source }

    guard let opened = windows.presenterWindows[caller.connection],
      opened.source == source.scriptWindowID, id == opened.opened
    else { return nil }

    return windows.controller(forScriptWindow: id)
  }

  /// True when the caller's own pane is remote-controlled. An external program has no own pane.
  private func sourceEnabled(_ caller: ScriptCaller, in controller: MainWindowController) -> Bool {
    guard caller.window == controller.scriptWindowID, let pane = caller.pane else { return false }

    return controller.control(of: pane).access == .remoteControlled
  }

  /// True when the pane is a member of a group the caller owns. Nesting grants nothing: the group
  /// must hold the pane as its own member.
  private func owns(_ pane: NodeID, _ caller: ScriptCaller, in controller: MainWindowController)
    -> Bool
  {
    controller.isMember(pane, ofGroupOwnedBy: GroupOwner(connection: caller.connection))
  }

  /// The caller may address the pane: it is remote-controlled, and it is the caller's own pane or
  /// a member of a group the caller owns. Position in the tree grants nothing.
  private func isAuthorized(
    _ pane: NodeID, for caller: ScriptCaller, in controller: MainWindowController
  ) -> Bool {
    controller.connectionMayAddress(
      pane, from: caller.window == controller.scriptWindowID ? caller.pane : nil,
      as: GroupOwner(connection: caller.connection))
  }

  /// A caller whose pane is disconnected keeps the groups it already owns. With none, it may do
  /// nothing but learn its binding.
  private func requireSomeAuthority(_ caller: ScriptCaller, in controller: MainWindowController)
    throws
  {
    guard !sourceEnabled(caller, in: controller) else { return }

    let owner = GroupOwner(connection: caller.connection)

    guard controller.paneArea.tree.groups.contains(where: { $0.owner == owner }) else {
      throw caller.isExternal ? Self.noPaneOpen : Self.disconnectedSource
    }
  }

  /// What a call needs its target to name.
  private enum Need {
    /// A pane. The call acts on the pane as a whole, such as opening a tab or a pane in it.
    case pane

    /// A tab, or a pane whose applet has one tab. An applet that opens more than one tab is
    /// commanded through a tab, never through its pane.
    case command
  }

  /// Finds the window, pane, applet, and tab a target names, and checks the caller may reach it.
  /// A place that is not open and a place the caller may not reach fail the same way, with the same
  /// text. A tab must be one the pane's applet still lists and the caller's tab scope holds.
  private func resolve(_ target: ScriptTarget, for caller: ScriptCaller, needing need: Need) throws
    -> (MainWindowController, NodeID, any Applet, AppletTabID?)
  {
    let controller = try window(of: caller)

    switch target {
    case .ownWindow:
      throw ScriptCallError.refused(
        "The own-window target names where a new pane opens, so only open-pane takes it.")

    case .ownTab:
      guard need == .command else {
        throw ScriptCallError.refused(
          "The own-tab target names a tab, and this call takes a pane. Find the pane with "
            + "find-panes.")
      }

      guard let pane = caller.pane, let tab = captureCaller(for: caller).sourceTab else {
        throw Self.noOwnTab
      }

      return try reach(pane, tab: tab, in: controller, for: caller, needing: need)

    case .place(let text):
      guard let place = identities.place(of: text) else { throw Self.noSuchPlace }

      // A kind error says the place exists, so it answers only after the reach check passes.

      switch place {
      case .window(let window):
        guard reachableWindow(window, for: caller) != nil else { throw Self.noSuchPlace }

        let wanted = need == .pane ? "a pane" : "a tab"

        throw ScriptCallError.badArgument(
          "The identity names a window, and this call takes \(wanted).")

      case .pane(let window, let pane):
        guard let controller = reachableWindow(window, for: caller) else { throw Self.noSuchPlace }

        return try reach(pane, tab: nil, in: controller, for: caller, needing: need)

      case .tab(let window, let pane, let tab):
        guard let controller = reachableWindow(window, for: caller) else { throw Self.noSuchPlace }

        let reached = try reach(pane, tab: tab, in: controller, for: caller, needing: need)

        guard need == .command else {
          throw ScriptCallError.badArgument(
            "The identity names a tab, and this call takes a pane. Find the pane with find-panes.")
        }

        return reached
      }
    }
  }

  private func reach(
    _ pane: NodeID, tab: AppletTabID?, in controller: MainWindowController,
    for caller: ScriptCaller,
    needing need: Need
  ) throws -> (MainWindowController, NodeID, any Applet, AppletTabID?) {
    guard isAuthorized(pane, for: caller, in: controller) else {
      try requireSomeAuthority(caller, in: controller)

      if controller.contains(pane: pane),
        (caller.window == controller.scriptWindowID && pane == caller.pane)
          || owns(pane, caller, in: controller)
      {
        throw ScriptCallError.refused(
          "The pane is disconnected. The user must enable remote control on it.")
      }

      throw Self.noSuchPlace
    }

    guard let applet = controller.paneArea.applet(for: pane), controller.contains(pane: pane)
    else { throw Self.noSuchPlace }

    if let tab {
      guard applet.publishedTabs.contains(tab),
        controller.tabScope(of: applet, in: pane, for: finder(for: caller, in: controller))
          .contains(tab)
      else { throw Self.noSuchPlace }
    }

    return (controller, pane, applet, tab)
  }

  // MARK: Arguments

  /// A directory a script names must be an absolute path to a folder that exists. The helper checks
  /// the same, but the app trusts nothing a helper sends.
  private func checkDirectory(
    _ directory: String, stillAllowed: @MainActor () throws -> Void
  ) async throws -> ResolvedDirectory {
    let bytes = Array(directory.utf8)

    guard !bytes.isEmpty, bytes.count <= ScriptProtocol.maxDirectoryBytes, !bytes.contains(0),
      bytes[0] == UInt8(ascii: "/")
    else { throw ScriptCallError.badArgument("the directory must be an absolute path") }

    return try await directories.named(
      directory, missing: "the directory does not exist", stillAllowed: stillAllowed)
  }

  /// A sheet holds the window's attention, and a pane's source must not change under it.
  private static let waitingForAnAnswer = ScriptCallError.refused(
    "the window is waiting for an answer to a question")

  /// Finds the window, pane, and applet a reference names, with no check of authority.
  private func locate(_ reference: ScriptPaneReference) throws -> (
    MainWindowController, NodeID, any Applet
  ) {
    guard let controller = windows.controller(forScriptWindow: reference.window) else {
      throw Self.noSuchPlace
    }

    let pane = NodeID(rawValue: reference.pane)

    guard let applet = controller.paneArea.applet(for: pane), controller.contains(pane: pane)
    else { throw Self.noSuchPlace }

    return (controller, pane, applet)
  }

  /// Text from a program, cleaned and cut by the sanitizer the status bar uses.
  static func reported(_ text: String) -> String {
    StatusText.bounded(text, maximumBytes: maxReportedBytes)
  }
}
