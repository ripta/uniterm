import AppKit
import AppletKit
import FileRouting
import Foundation
import PaneModel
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
public struct RoutedPane {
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
public struct RoutedOpenReport {
  public var opened: [RoutedPane] = []
  public var failures: [String] = []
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
  let pathKind: PathKindReader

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
  public init(
    windows: WindowSet, declarations: [AppletTypeDeclaration],
    factories: [String: AppletSourceFactory],
    preparations: [String: AppletSourcePreparation] = [:], tabbedTypes: Set<String> = [],
    pageLoadingTypes: Set<String> = [],
    types: any ContentTypeSystem = SystemContentTypes(),
    store: SavedChoiceStore, chooser: Chooser? = nil,
    confirmBatch: @escaping CloseConfirmer = CloseDialog.present,
    confirmPrepared: @escaping CloseConfirmer = CloseDialog.present,
    sheetSleeper: @escaping SheetSleeper = RoutedOpener.sheetPoll,
    pathKind: @escaping PathKindReader = PathInspector.kind,
    handoff: any SystemHandoff = WorkspaceHandoff(),
    confirmHandoff: @escaping HandoffConfirmer = CloseDialog.presentEnding
  ) {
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
    self.pathKind = pathKind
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

  /// The router over the declarations and the saved choices as they stand now. A caller that
  /// already knows the path's kind passes it, so the path is not looked at again.
  func fileRouter(kind: FileKind? = nil) -> FileRouter {
    var reader = pathKind

    if let kind { reader = { _ in .success(kind) } }

    return FileRouter(
      declarations: declarations, types: types, savedChoices: store.choices(), pathKind: reader)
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
  @discardableResult
  public func open(
    _ files: [URL], from anchor: RouteAnchor?, options: RoutedOpenOptions = RoutedOpenOptions()
  ) async -> RoutedOpenReport {
    if !options.countApproved {
      guard await approveBatch(of: files.count, over: Self.window(for: anchor)) else {
        return RoutedOpenReport()
      }
    }

    let decisions = await fileRouter().decisions(for: files)

    var report = RoutedOpenReport()
    var ready: [Ready] = []

    // A type with a preparation reads its file and asks its question here, one file at a time, so
    // the batch question comes first and each file's own question follows it in order.
    func open(_ file: URL, as typeID: String, start: String, type: String) async {
      guard preparations[typeID] != nil else {
        return make(file, typeID: typeID, startDirectory: start, into: &ready, report: &report)
      }

      switch await prepare(file, type: type, typeID: typeID, over: Self.window(for: anchor)) {
      case .ready(let prepared):
        make(
          file, typeID: typeID, startDirectory: start, prepared: prepared, into: &ready,
          report: &report)

      case .refused(let message):
        report.failures.append(message)

      case .cancelled:
        break
      }
    }

    for decision in decisions {
      switch decision {
      case .refused(let file, let refusal):
        report.failures.append(refusal.message(for: file))

      case .open(let file, let typeID, let startDirectory, let type):
        await open(file, as: typeID, start: startDirectory, type: type)

      case .choose(let file, let candidates, let startDirectory, let type):
        guard let chooser else {
          report.failures.append(Self.ambiguity(of: file, type: type, candidates: candidates))
          continue
        }

        if let picked = await chooser(RouteChoice(file: file, type: type, candidates: candidates)) {
          await open(file, as: picked, start: startDirectory, type: type)
        }
      }
    }

    let live = Self.live(anchor)
    place(ready, anchor: live, batch: files.count > 1, report: &report)
    summarize(report.failures, total: files.count, anchor: live)

    return report
  }

  /// Opens one file with the applet the user picks in the Open With chooser. The chooser lists
  /// every applet that declares the file's type, and it can save the pick or clear a saved one.
  /// The file then walks to the nearest pane of the picked applet, as File > Open does, and opens
  /// in a new pane beside the anchor when the window has none. Clearing routes the file again by
  /// rank. Cancelling opens nothing.
  ///
  /// The chooser hangs from the anchor's window and is gone before the pane is placed, so a sheet
  /// never makes the window look full.
  @discardableResult
  public func openWithChoice(
    _ file: URL, from anchor: RouteAnchor?, present: OpenWithPresenter
  ) async -> RoutedOpenReport {
    let router = fileRouter()

    var report = RoutedOpenReport()

    let inspection = await router.inspection(of: file)

    guard case .ready(_, let type, let startDirectory) = inspection else {
      if case .refused(let refusal) = inspection {
        report.failures.append(refusal.message(for: file))
      }

      summarize(report.failures, total: 1, anchor: Self.live(anchor))
      return report
    }

    guard
      let model = OpenWithModel(
        file: file, type: type, candidates: router.candidates(forType: type), store: store)
    else {
      report.failures.append(RouteRefusal.unsupported(type: type).message(for: file))
      summarize(report.failures, total: 1, anchor: Self.live(anchor))
      return report
    }

    switch await present(model, anchor?.controller.window) {
    case .open(let typeID, let save):
      let groups = await prepared(
        [
          WalkGroup(
            appletTypeID: typeID,
            files: [WalkItem(file: file, startDirectory: startDirectory, type: type)])
        ], over: anchor, report: &report)

      let origin = OpenWalk.origin(for: anchor, in: windows, caller: .user)
      await deliver(groups, from: origin, batch: false, report: &report)
      summarize(report.failures, total: 1, anchor: origin)

      if save == .wroteNothing {
        post(level: .warning, text: Self.choiceNotSavedNotice(forType: type), anchor: origin)
      }

      return report

    case .clearedSavedChoice:
      return await openNearest([file], from: anchor)

    case .cancelled:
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

  private static func window(for anchor: RouteAnchor?) -> NSWindow? {
    anchor?.controller.window
  }

  static func live(_ anchor: RouteAnchor?) -> RouteAnchor? {
    anchor.flatMap { $0.controller.window != nil ? $0 : nil }
  }

  /// Makes the applet a routed file opens in, through the applet's own source factory. A type with
  /// no factory throws `NoAppletForFile`, and a factory's own error passes through.
  ///
  /// A type with a preparation throws `NeedsPreparation`, so no path makes its pane without the
  /// read and the question.
  func makeApplet(for file: URL, typeID: String, startDirectory: String) throws -> any Applet {
    guard preparations[typeID] == nil else { throw NeedsPreparation(file: file) }

    guard let factory = factories[typeID] else { throw NoAppletForFile(file: file) }

    return try factory(file, startDirectory)
  }

  /// Makes the applet from what its preparation read. The file is not read again.
  func makeApplet(
    prepared: PreparedSource, for file: URL, typeID: String, startDirectory: String
  ) throws -> any Applet {
    guard let preparation = preparations[typeID] else { throw NoAppletForFile(file: file) }

    return try preparation.make(prepared, file, startDirectory)
  }

  func make(
    _ file: URL, typeID: String, startDirectory: String, prepared: PreparedSource? = nil,
    into ready: inout [Ready], report: inout RoutedOpenReport
  ) {
    do {
      let applet =
        try prepared.map {
          try makeApplet(prepared: $0, for: file, typeID: typeID, startDirectory: startDirectory)
        } ?? makeApplet(for: file, typeID: typeID, startDirectory: startDirectory)

      ready.append((file, applet))
    } catch let missing as NoAppletForFile {
      report.failures.append(missing.text)
    } catch {
      report.failures.append(
        "\u{201C}\(file.lastPathComponent)\u{201D} could not be opened: "
          + error.localizedDescription)
    }
  }

  private func place(
    _ ready: [Ready], anchor: RouteAnchor?, batch: Bool, report: inout RoutedOpenReport
  ) {
    var current: MainWindowController?

    for item in ready {
      let routed =
        batch
        ? current.flatMap { placeInLargest(item, in: $0) }
        : anchor.flatMap { placeBeside(item, anchor: $0) }

      if let routed {
        report.opened.append(routed)
        continue
      }

      do {
        let controller = try windows.open(routing: item.applet)
        current = controller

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

  func placeBeside(_ item: Ready, anchor: RouteAnchor) -> RoutedPane? {
    guard let pane = anchor.controller.placeRouted(item.applet, beside: anchor.pane) else {
      return nil
    }

    return RoutedPane(file: item.file, controller: anchor.controller, pane: pane)
  }

  func placeInLargest(_ item: Ready, in controller: MainWindowController) -> RoutedPane? {
    guard let pane = controller.placeRoutedInLargestPane(item.applet) else { return nil }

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
