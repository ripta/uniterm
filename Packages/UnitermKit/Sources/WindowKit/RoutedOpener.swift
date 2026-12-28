import AppKit
import AppletKit
import FileRouting
import Foundation
import PaneModel
import SourceAccess
import StatusKit

/// The pane a request came from. A routed pane opens beside it.
public struct RouteAnchor {
  public let controller: MainWindowController
  public let pane: NodeID

  public init(controller: MainWindowController, pane: NodeID) {
    self.controller = controller
    self.pane = pane
  }
}

/// Where one routed file went.
public struct RoutedPane: Sendable {
  public let file: URL
  public let controller: MainWindowController
  public let pane: NodeID
}

/// Shows the Open With chooser for a model and says what the user did. Tests inject their own.
public typealias OpenWithPresenter =
  @MainActor (_ model: OpenWithModel, _ window: NSWindow?) async -> OpenWithOutcome

/// What a program's authority says about one open through `RoutedOpener.open`.
///
/// The options govern only the batch confirmation. The default asks about a large batch itself.
/// Where the files land, and that the new pane takes focus, do not depend on them.
public struct RoutedOpenOptions: Sendable, Equatable {
  /// A question that listed these files already asked the user, so the batch confirmation is
  /// skipped. The count the question named is the count that opens. A standing grant asks nothing,
  /// so an open it admits keeps the default options and asks about a large batch.
  public var countApproved = false

  public init(countApproved: Bool = false) {
    self.countApproved = countApproved
  }

  /// An open the user approved by name and count, for a program that asked. A standing grant never
  /// makes one.
  public static let approvedProgram = RoutedOpenOptions(countApproved: true)
}

/// The router has no factory for the file's applet type. The text is already a sentence.
struct NoAppletForFile: LocalizedError {
  let file: URL

  var text: String { "\u{201C}\(file.lastPathComponent)\u{201D} has no applet to open it." }

  var errorDescription: String? { text }
}

/// What an open did. The failures are already posted as one message.
public struct RoutedOpenReport: Sendable {
  public var opened: [RoutedPane] = []
  public var failures: [String] = []

  /// Set while files still wait. It ends once each has opened, failed, or been cancelled.
  public var waiting: Task<Void, Never>?
}

/// The one route from a path to a pane. It asks the router which applet type opens each file, off
/// the main thread, then hands it to a pane.
///
/// The user's opens from Finder, the Dock, File > Open, and a click on a path in a terminal walk
/// to the nearest pane that opens each file, through `openNearest`. A link a pane asks to open
/// walks through `route`.
///
/// A program's open never walks. `uniterm open` and an allowed Launch Services sender go through
/// `open`, which makes a new pane for each file: a single file opens beside the anchor pane, and a
/// batch opens in one new window, each file splitting the largest pane there. A script's or
/// controller's `open-file` goes through `programFileRoute`, and can add a tab to a pane it names.
///
/// A new pane that finds no room, or whose window has a sheet, opens in a new window instead. A
/// routed pane starts in its file's folder, wherever it lands.
@MainActor
public final class RoutedOpener {
  /// Asks the user which applet opens a file that several applets claim equally. Nil cancels.
  public typealias Chooser = @MainActor (_ choice: RouteChoice) async -> String?

  /// One file that several applets claim equally.
  public struct RouteChoice {
    public let file: URL
    public let type: String
    public let candidates: [AppletTypeDeclaration]
  }

  /// Waits one poll interval while a sheet detaches. Tests inject their own.
  public typealias SheetSleeper = @MainActor () async -> Void

  typealias Ready = (file: URL, applet: any Applet)

  let windows: WindowSet
  let declarations: [AppletTypeDeclaration]
  let factories: [String: AppletSourceFactory]
  let preparations: [String: AppletSourcePreparation]
  let confirmPrepared: CloseConfirmer
  let tabbedTypes: Set<String>
  let pageLoadingTypes: Set<String>
  let types: any ContentTypeSystem
  let store: SavedChoiceStore
  let chooser: Chooser?
  let confirmBatch: CloseConfirmer
  let sheetSleeper: SheetSleeper
  let handoff: any SystemHandoff
  let confirmHandoff: HandoffConfirmer
  var handoffQueues: [ObjectIdentifier: HandoffQueue] = [:]
  let noWindowQueue = HandoffQueue()
  let look: FileLooker

  /// The looker for a path a pane showed as text.
  let lookShown: FileLooker

  /// The room for checked files held between their looks and their viewers' reads.
  let checkedFiles: CheckedFileBudget

  /// The turns a preparation's read takes, shared with the viewers.
  let reads: DriveReads
  let patience: OpenPatience
  let gather: OpenPatience
  let now: @MainActor () -> TimeInterval
  let secondsSinceKey: @MainActor () -> TimeInterval

  /// Each window opened only to hold the banner of files that wait.
  var holding: [ObjectIdentifier: HoldingWindow] = [:]

  /// A batch of more files than this asks for a confirmation before anything is placed.
  public static let confirmationThreshold = BatchOpen.confirmationThreshold

  /// The most failure messages one summary names before it counts the rest.
  static let namedFailures = 3

  /// How many times a sheet gets a chance to detach.
  static let sheetPolls = 25

  public static let sheetPoll: SheetSleeper = {
    try? await Task.sleep(for: .milliseconds(20))
  }

  /// Makes the router.
  ///
  /// `tabbedTypes` names the applet types whose new pane holds a tab for each file, so a batch's
  /// files of one such type share one new pane. Every other type opens one new pane for each file,
  /// as the terminal does for a folder.
  ///
  /// `pageLoadingTypes` names the applet types whose pane loads a page, such as the browser. A
  /// program that makes such a pane needs browser navigation, whatever the file holds.
  ///
  /// `preparations` names the applet types whose file is read before any pane exists. Such a type
  /// opens only through its preparation, and an entry in `factories` for it is never used.
  /// `confirmPrepared` asks a preparation's question.
  ///
  /// `look` is how a file is looked at before it is routed, and no thread of the app waits in it.
  /// `lookShown` is how a path clicked in a terminal is looked at, which follows no link. Without
  /// one, nothing opens from such a click.
  /// `patience` is how long it may take before the banner shows it, and `gather` how long the
  /// failures of files that waited are gathered before they are posted.
  public init(
    windows: WindowSet, declarations: [AppletTypeDeclaration],
    factories: [String: AppletSourceFactory], look: @escaping FileLooker,
    lookShown: @escaping FileLooker = { _, _ in .refused(.nothingThere) },
    patience: @escaping OpenPatience = RoutedOpener.halfSecond,
    gather: @escaping OpenPatience = RoutedOpener.halfSecond,
    now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    secondsSinceKey: @escaping @MainActor () -> TimeInterval = {
      CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    },
    preparations: [String: AppletSourcePreparation] = [:], tabbedTypes: Set<String> = [],
    pageLoadingTypes: Set<String> = [],
    types: any ContentTypeSystem = SystemContentTypes(),
    store: SavedChoiceStore, chooser: Chooser? = nil,
    confirmBatch: @escaping CloseConfirmer = CloseDialog.present,
    confirmPrepared: @escaping CloseConfirmer = CloseDialog.present,
    sheetSleeper: @escaping SheetSleeper = RoutedOpener.sheetPoll,
    handoff: any SystemHandoff = WorkspaceHandoff(),
    confirmHandoff: @escaping HandoffConfirmer = CloseDialog.presentEnding,
    checkedFiles: CheckedFileBudget = CheckedFileBudget(), reads: DriveReads = .shared
  ) {
    self.reads = reads
    self.checkedFiles = checkedFiles
    self.windows = windows
    self.declarations = declarations
    self.factories = factories
    self.preparations = preparations
    self.confirmPrepared = confirmPrepared
    self.tabbedTypes = tabbedTypes
    self.pageLoadingTypes = pageLoadingTypes
    self.types = types
    self.store = store
    self.chooser = chooser
    self.confirmBatch = confirmBatch
    self.sheetSleeper = sheetSleeper
    self.look = look
    self.lookShown = lookShown
    self.patience = patience
    self.gather = gather
    self.now = now
    self.secondsSinceKey = secondsSinceKey
    self.handoff = handoff
    self.confirmHandoff = confirmHandoff
  }

  /// Gives a sheet that just answered time to leave its window. A window with a sheet attached
  /// takes no new pane, and one placed then would land in a new window. The wait is bounded, so a
  /// sheet that stays still gets the answer a window with a sheet gets.
  static func waitForSheetToDetach(from window: NSWindow?, sleeper: SheetSleeper) async {
    var polls = 0

    while let window, window.attachedSheet != nil, polls < sheetPolls {
      polls += 1
      await sleeper()
    }
  }

  /// The router over the declarations and the saved choices as they stand now.
  func fileRouter() -> FileRouter {
    FileRouter(declarations: declarations, types: types, savedChoices: store.choices())
  }

  /// The refusal of a file several applets win equally, for an open that asks no one.
  static func ambiguity(
    of file: URL, type: String, candidates: [AppletTypeDeclaration]
  ) -> String {
    RouteRefusal.ambiguous(type: type, applets: candidates.map(\.displayName)).message(for: file)
  }

  /// Routes the files to new panes, with no walk. `uniterm open` and an allowed Launch Services
  /// sender come here. The router sees the saved choices as they are now.
  ///
  /// A batch above the confirmation threshold asks first, before any path is looked at, and a
  /// refusal opens nothing. A program's open, through the launch coordinator, reaches the question
  /// here. The user's opens ask in `openNearest` instead. An approval that already named the count
  /// says so in `options`, and the batch is not asked about twice.
  ///
  /// Every file is looked at once, and the ones that answer open in the order they came. One that
  /// takes longer waits in the window's banner and opens when it answers, so it holds back no other.
  @discardableResult
  public func open(
    _ files: [URL], from anchor: RouteAnchor?, options: RoutedOpenOptions = RoutedOpenOptions(),
    again: Bool = false
  ) async -> RoutedOpenReport {
    await open(files, from: anchor, options: options, again: again, repeating: nil)
  }

  private func open(
    _ files: [URL], from anchor: RouteAnchor?, options: RoutedOpenOptions, again: Bool,
    repeating: OpenRequest?
  ) async -> RoutedOpenReport {
    if !options.countApproved {
      guard await approveBatch(of: files.count, over: window(for: anchor)) else {
        return RoutedOpenReport()
      }
    }

    var report = RoutedOpenReport()
    let request = repeating ?? OpenRequest(isBatch: files.count > 1)
    let context = context(for: anchor, request: request)
    context.retry = RetryGroup(order: files) { [weak self] failed in
      Task {
        _ = await self?.open(
          failed, from: anchor, options: .approvedProgram, again: true, repeating: request)
      }
    }
    let pending = looks(at: files, again: again)
    let batch = request.isBatch

    await settle(pending)

    let early = pending.filter { $0.result != nil }
    let held = hold(pending.filter { $0.result == nil }, for: context)
    var ready: [Ready] = []

    for item in early {
      await routed(
        item, context: context, batch: batch, into: &ready, report: &report)
    }

    showUnchecked(for: context)

    var standing = live(anchor)

    if !ready.isEmpty {
      var placed = report

      await placeInTurn(context) { [self] in
        standing = live(anchor)

        // A late file of this open may have its pane by now, and it keeps the keyboard.
        place(
          ready, anchor: standing, batch: batch, context: context,
          focus: !context.landed && mayFocusAtOnce(context), report: &placed)
        context.landed = context.landed || !placed.opened.isEmpty
      }

      report = placed
    }

    summarize(report.failures, total: files.count, anchor: standing)

    let looks = follow(held, for: context) { [weak self] item in
      await self?.openLate(item, batch: batch, total: files.count, context: context)
    }
    report.waiting = waiting(for: context, after: looks)

    return report
  }

  /// Opens one file of a program's open that waited.
  private func openLate(
    _ item: PendingLook, batch: Bool, total: Int, context: OpenContext
  ) async {
    var report = RoutedOpenReport()
    var ready: [Ready] = []

    await routed(item, context: context, batch: batch, into: &ready, report: &report)
    showUnchecked(for: context)

    var anchor = lateAnchor(context)

    if !ready.isEmpty {
      var placed = report

      await placeInTurn(context) { [self] in
        anchor = lateAnchor(context)
        place(
          ready, anchor: anchor, batch: batch, context: context, focus: mayFocus(context),
          report: &placed)
        context.landed = context.landed || !placed.opened.isEmpty
      }

      report = placed
    }

    summarizeLate(report.failures, total: total, anchor: anchor, for: context)
    discardRefused(report, for: context)
  }

  /// Makes the applet of one looked-at file of a program's open. A type with a preparation reads
  /// its file and asks its question here, one file at a time, so the batch question comes first
  /// and each file's own question follows it.
  private func routed(
    _ item: PendingLook, context: OpenContext, batch: Bool,
    into ready: inout [Ready], report: inout RoutedOpenReport
  ) async {
    let file = item.file
    let typeID: String
    let start: String
    let type: String
    let source: SourceFile

    switch item.handOver() {
    case nil:
      return

    case .unchecked(let reason):
      report.failures.append(couldNotCheck(file, reason: reason, for: context))
      return

    case .refused(let refusal):
      report.failures.append(refusal.message(for: file))
      return

    case .found(let facts):
      source = self.source(for: file, facts: facts)

      switch fileRouter().decide(file, facts: facts) {
      case .refused(_, let refusal):
        report.failures.append(refusal.message(for: file))
        return

      case .open(_, let id, let directory, let content):
        (typeID, start, type) = (id, directory, content)

      case .choose(_, let candidates, let directory, let content):
        guard let chooser else {
          report.failures.append(Self.ambiguity(of: file, type: content, candidates: candidates))
          return
        }

        let choice = RouteChoice(file: file, type: content, candidates: candidates)

        var answer: String?

        await context.asking.take { [self] in
          let untouched = isUntouched(context)
          answer = await chooser(choice)
          answered(context, wasUntouched: untouched)
        }

        guard let picked = answer else { return }

        (typeID, start, type) = (picked, directory, content)
      }
    }

    guard preparations[typeID] != nil else {
      return make(source, typeID: typeID, startDirectory: start, into: &ready, report: &report)
    }

    let gate = QuestionGate(context: context) { [weak self] source in
      self?.offerQuestion(about: file, source, typeID: typeID, for: context) { prepared in
        self?.openAsked(
          file, typeID: typeID, startDirectory: start, prepared: prepared, batch: batch,
          context: context)
      }
    }

    let read = await readInTime(source, type: type, typeID: typeID, for: context) {
      [weak self] read in
      await context.asking.take {
        guard let self else { return }

        var report = RoutedOpenReport()
        var ready: [Ready] = []

        await self.ask(
          after: read, of: source, typeID: typeID, startDirectory: start, context: context,
          gate: gate, into: &ready, report: &report)
        self.showUnchecked(for: context)

        self.placing(context) {
          let anchor = self.lateAnchor(context)
          self.place(
            ready, anchor: anchor, batch: batch, context: context, focus: self.mayFocus(context),
            report: &report)
          context.landed = context.landed || !report.opened.isEmpty
          self.summarizeLate(report.failures, total: 1, anchor: anchor, for: context)
          self.discardRefused(report, for: context)
        }
      }
    }

    guard let read else { return }

    var (made, said) = (ready, report)

    await context.asking.take { [self] in
      await ask(
        after: read, of: source, typeID: typeID, startDirectory: start, context: context,
        gate: gate, into: &made, report: &said)
    }

    (ready, report) = (made, said)
  }

  /// Asks the question of a file that a program's open read, and makes its applet once confirmed.
  private func ask(
    after read: SourceRead, of source: SourceFile, typeID: String, startDirectory start: String,
    context: OpenContext, gate: QuestionGate, into ready: inout [Ready],
    report: inout RoutedOpenReport
  ) async {
    let file = source.url
    let window = window(for: context.anchor) ?? context.home?.window

    switch await confirm(read, of: file, typeID: typeID, over: window, gate: gate) {
    case .ready(let prepared):
      make(
        source, typeID: typeID, startDirectory: start, prepared: prepared, into: &ready,
        report: &report)

    case .refused(let message):
      report.failures.append(message)

    case .unchecked(let reason):
      report.failures.append(couldNotCheck(file, reason: reason, for: context))

    case .cancelled, .deferred:
      break
    }
  }

  /// Places a file of a program's open whose question the user asked for from the banner.
  private func openAsked(
    _ file: URL, typeID: String, startDirectory: String, prepared: PreparedSource, batch: Bool,
    context: OpenContext
  ) {
    var report = RoutedOpenReport()
    var ready: [Ready] = []

    make(
      SourceFile(file), typeID: typeID, startDirectory: startDirectory, prepared: prepared,
      into: &ready, report: &report)

    let anchor = lateAnchor(context)
    place(ready, anchor: anchor, batch: batch, context: context, focus: true, report: &report)
    summarize(report.failures, total: 1, anchor: anchor)
  }

  /// Opens one file with the applet the user picks in the Open With chooser. The chooser lists
  /// every applet that declares the file's type, and it can save the pick or clear a saved one.
  /// The file then walks to the nearest pane of the picked applet, as File > Open does, and opens
  /// in a new pane beside the anchor when the window has none. Clearing routes the file again by
  /// rank. Cancelling opens nothing.
  ///
  /// The chooser hangs from the anchor's window and is gone before the pane is placed, so a sheet
  /// never makes the window look full. A file that waited never brings the chooser up over a user
  /// who moved on. It stays in the banner, ready, and the user asks for the chooser there.
  @discardableResult
  public func openWithChoice(
    _ file: URL, from anchor: RouteAnchor?, present: @escaping OpenWithPresenter
  ) async -> RoutedOpenReport {
    await openWithChoice(file, from: anchor, again: false, present: present)
  }

  private func openWithChoice(
    _ file: URL, from anchor: RouteAnchor?, again: Bool, present: @escaping OpenWithPresenter
  ) async -> RoutedOpenReport {
    let context = context(for: anchor, request: OpenRequest(isBatch: false))
    context.retry = RetryGroup(order: [file]) { [weak self] _ in
      Task { _ = await self?.openWithChoice(file, from: anchor, again: true, present: present) }
    }

    let pending = PendingLook(file, again: again, look: look, budget: checkedFiles)

    await settle([pending])

    if pending.result != nil {
      return await choose(for: pending, context: context, waited: false, present: present)
    }

    var report = RoutedOpenReport()
    let held = hold([pending], for: context)

    await follow(held, for: context) { [weak self] look in
      guard let self else { return }

      report = await choose(for: look, context: context, waited: true, present: present)
    }?.value

    return report
  }

  private func choose(
    for pending: PendingLook, context: OpenContext, waited: Bool,
    present: @escaping OpenWithPresenter
  ) async -> RoutedOpenReport {
    var report = RoutedOpenReport()
    let file = pending.file
    let anchor = context.anchor

    func failed(_ message: String) -> RoutedOpenReport {
      report.failures.append(message)
      summarize(report.failures, total: 1, anchor: live(anchor))

      return report
    }

    let facts: FileFacts

    switch pending.result {
    case .found(let found):
      facts = found

    case .refused(let refusal):
      return failed(refusal.message(for: file))

    case .unchecked(let reason):
      let message = couldNotCheck(file, reason: reason, for: context)
      showUnchecked(for: context)

      return failed(message)

    case nil:
      return report
    }

    guard case .ready(_, let type, let start) = FileRouter.inspection(of: file, facts: facts) else {
      return failed(RouteRefusal.unsupported(type: nil).message(for: file))
    }

    guard
      let model = OpenWithModel(
        file: file, type: type, candidates: fileRouter().candidates(forType: type), store: store)
    else {
      return failed(RouteRefusal.unsupported(type: type).message(for: file))
    }

    let item = WalkItem(
      source: source(for: file, facts: facts), startDirectory: start, type: type)

    if waited, !isUntouched(context) {
      home(for: context)?.openWaits.offer(file, button: "Open With\u{2026}") { [weak self] in
        Task {
          _ = await self?.ask(model, about: item, for: context, present: present)
        }
      }

      return report
    }

    return await ask(model, about: item, for: context, present: present)
  }

  /// Shows the chooser and opens the file as the user picked. A question that follows the pick
  /// waits in the banner when the user has moved on while the file was read, as any other does.
  private func ask(
    _ model: OpenWithModel, about item: WalkItem, for context: OpenContext,
    present: OpenWithPresenter
  ) async -> RoutedOpenReport {
    var report = RoutedOpenReport()
    let anchor = context.anchor
    let asked = OpenWalk.origin(for: anchor, in: windows, caller: .user)

    switch await present(model, asked?.controller.window) {
    case .open(let typeID, let save):
      // The pick is the user's latest word on the open, so what they did before it does not count.
      answered(context, wasUntouched: true)

      let groups = await prepared(
        [WalkGroup(appletTypeID: typeID, files: [item])], over: anchor, report: &report,
        context: context, gate: gates(for: context, batch: false),
        late: landingRead(batch: false, total: 1, context: context))

      let origin = OpenWalk.origin(for: anchor, in: windows, caller: .user)
      await deliver(groups, from: origin, batch: false, report: &report)
      summarize(report.failures, total: 1, anchor: origin)

      // A window made for the banner has its file now.
      if !report.opened.isEmpty, let controller = origin?.controller { releaseHolding(controller) }

      if save == .wroteNothing {
        post(level: .warning, text: Self.choiceNotSavedNotice(forType: item.type), anchor: origin)
      }

      report.waiting = waiting(for: context, after: nil)

      return report

    case .clearedSavedChoice:
      return await openNearest([item.file], from: anchor)

    case .cancelled:
      if let controller = asked?.controller { discardIfUnused(controller) }

      return report
    }
  }

  private func approveBatch(of count: Int, over window: NSWindow?) async -> Bool {
    guard count > Self.confirmationThreshold else { return true }

    let question = CloseConfirmation(
      title: "Open \(count) files?",
      detail: "uniterm opens one pane for each of the \(count) files.",
      confirmTitle: "Open", cancelTitle: "Cancel")

    return await confirmBatch(question, window)
  }

  func window(for anchor: RouteAnchor?) -> NSWindow? {
    live(anchor)?.controller.window
  }

  /// The anchor while its window is open. A closed window keeps its `NSWindow`, so only the window
  /// set says.
  func live(_ anchor: RouteAnchor?) -> RouteAnchor? {
    anchor.flatMap { windows.holds($0.controller) ? $0 : nil }
  }

  /// Opens a window for a routed pane. Without `focus` it takes no keyboard and goes behind the
  /// window that was key last, so it covers nothing the user is typing in.
  /// The front window's status bar then names `file`, since nothing else shows that it opened.
  func openWindow(routing applet: any Applet, for file: URL, focus: Bool) throws
    -> MainWindowController
  {
    let front = windows.launchAnchorController
    let controller = try windows.open(routing: applet, makeKey: focus)

    if !focus, let front, let frontWindow = front.window {
      controller.window?.order(.below, relativeTo: frontWindow.windowNumber)
      front.statusCenter.post(
        level: .info,
        text: "\u{201C}\(file.lastPathComponent)\u{201D} opened in another window.")
    }

    return controller
  }

  /// Makes the applet a routed file opens in, through the applet's own source factory. A type with
  /// no factory throws `NoAppletForFile`, and a factory's own error passes through.
  ///
  /// A type with a preparation throws `NeedsPreparation`, so no path makes its pane without the
  /// read and the question.
  func makeApplet(for source: SourceFile, typeID: String, startDirectory: String) throws
    -> any Applet
  {
    let file = source.url

    guard preparations[typeID] == nil else { throw NeedsPreparation(file: file) }

    guard let factory = factories[typeID] else { throw NoAppletForFile(file: file) }

    return try factory(source, startDirectory)
  }

  /// Makes the applet from what its preparation read. The file is not read again.
  func makeApplet(
    prepared: PreparedSource, for file: URL, typeID: String, startDirectory: String
  ) throws -> any Applet {
    guard let preparation = preparations[typeID] else { throw NoAppletForFile(file: file) }

    return try preparation.make(prepared, file, startDirectory)
  }

  func make(
    _ source: SourceFile, typeID: String, startDirectory: String, prepared: PreparedSource? = nil,
    into ready: inout [Ready], report: inout RoutedOpenReport
  ) {
    let file = source.url

    do {
      let applet =
        try prepared.map {
          try makeApplet(prepared: $0, for: file, typeID: typeID, startDirectory: startDirectory)
        } ?? makeApplet(for: source, typeID: typeID, startDirectory: startDirectory)

      ready.append((file, applet))
    } catch let missing as NoAppletForFile {
      report.failures.append(missing.text)
    } catch {
      report.failures.append(
        "\u{201C}\(file.lastPathComponent)\u{201D} could not be opened: "
          + error.localizedDescription)
    }
  }

  /// Places the panes of a program's open. A batch shares one new window. A window that was opened
  /// to hold the banner takes the panes, when there is no other place they were asked to go.
  private func place(
    _ ready: [Ready], anchor: RouteAnchor?, batch: Bool, context: OpenContext, focus: Bool,
    report: inout RoutedOpenReport
  ) {
    let held = context.home.flatMap { home in
      holding[ObjectIdentifier(home)] != nil && windows.holds(home) ? home : nil
    }

    if let overflow = context.request.overflow, !windows.holds(overflow) {
      context.request.overflow = nil
    }

    for item in ready {
      let beside =
        anchor ?? held.map { RouteAnchor(controller: $0, pane: $0.focusedPane) }
      let routed =
        batch
        ? (context.request.overflow ?? held).flatMap {
          placeInLargest(item, in: $0, focus: focus)
        }
        : beside.flatMap { placeBeside(item, anchor: $0, focus: focus) }

      if let routed {
        report.opened.append(routed)
        releaseHolding(routed.controller)
        continue
      }

      do {
        let controller = try openWindow(routing: item.applet, for: item.file, focus: focus)
        context.request.overflow = controller

        if let pane = controller.paneIDs.first {
          report.opened.append(RoutedPane(file: item.file, controller: controller, pane: pane))
        }
      } catch {
        item.applet.close()
        report.failures.append(
          "\u{201C}\(item.file.lastPathComponent)\u{201D} could not be opened: "
            + error.localizedDescription)
      }
    }
  }

  func placeBeside(_ item: Ready, anchor: RouteAnchor, focus: Bool = true) -> RoutedPane? {
    let controller = anchor.controller

    guard
      let pane = controller.placeRouted(item.applet, beside: anchor.pane, focus: focus)
    else {
      return nil
    }

    return RoutedPane(file: item.file, controller: anchor.controller, pane: pane)
  }

  func placeInLargest(
    _ item: Ready, in controller: MainWindowController, focus: Bool = true
  ) -> RoutedPane? {
    guard let pane = controller.placeRoutedInLargestPane(item.applet, focus: focus) else {
      return nil
    }

    return RoutedPane(file: item.file, controller: controller, pane: pane)
  }

  /// Posts one message for every file that failed, however many there were.
  func summarize(_ failures: [String], total: Int, anchor: RouteAnchor?) {
    guard !failures.isEmpty else { return }

    let text: String

    if failures.count == 1 {
      text = failures[0]
    } else {
      let named = failures.prefix(Self.namedFailures).joined(separator: " ")
      let more = failures.count - Self.namedFailures
      let rest = more > 0 ? " And \(more) more." : ""
      text = "\(failures.count) of \(total) files were not opened. \(named)\(rest)"
    }

    post(level: .warning, text: text, anchor: anchor)
  }

  /// Tells the user that a pick they asked to save was not saved.
  static func choiceNotSavedNotice(forType type: String) -> String {
    "Your choice for \(type) files was not saved. " + SavedChoiceStore.unreadableWholeValueSentence
  }

  func post(level: StatusLevel, text: String, anchor: RouteAnchor?) {
    if let anchor {
      anchor.controller.statusCenter.post(level: level, text: text)
    } else {
      windows.post(level: level, text: text)
    }
  }
}
