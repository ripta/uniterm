import AppKit
import AppletKit
import DefaultsTestSupport
import DirectoryTestSupport
import FileRouting
import PaneModel
import Preferences
import RoutingTestSupport
import SourceAccess
import UniformTypeIdentifiers
import XCTest

@testable import WindowKit

/// Records every path the router looked at. A request that is pending, denied, withdrawn, or whose
/// sender exited must leave it empty, since a look at a program-chosen path can raise a privacy
/// prompt under uniterm's name. Pass `reader` as the fixture's `pathKind`, which its looker reads through.
final class PathSpy: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [String] = []

  var looked: [String] { lock.withLock { seen } }

  var reader: PathKindReader {
    { [self] url in
      lock.withLock { seen.append(url.path) }

      return DiskLook.kind(of: url)
    }
  }
}

/// Windows, a router, and fixture applets. A text file routes to a viewer. A folder routes to a
/// fixture terminal. Types come from the real type database, so the fixtures use real files.
@MainActor
final class RoutingFixture {
  let testDefaults = TestDefaults(prefix: "uniterm-routing")
  let defaults: UserDefaults
  let log = AppletLog()
  let windows: WindowSet
  let opener: RoutedOpener
  let directory: URL

  /// With `terminalAlsoOpensText`, the terminal claims plain text as an alternate, so the viewer
  /// owns text and the chooser lists both.
  ///
  /// `pathKind` is the looker's one read of a path's kind. A test passes a reader that records what it was
  /// asked.
  ///
  /// A fixture tab-file applet owns PDF, and its file is read by a preparation before its pane is
  /// made. A file that starts with `ask` asks a question, and one that starts with `refuse` is
  /// refused. `prepareLog` records each read off the main actor.
  init(
    terminalAlsoOpensText: Bool = false, pathKind: @escaping PathKindReader = DiskLook.kind
  ) throws {
    directory = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-routed-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    defaults = testDefaults.defaults

    let store = SettingsStore(defaults: defaults)
    let appearance = AppearanceController(store: store)
    let log = log

    let makeApplet: AppletFactory = { _, directory in
      log.requested.append(directory?.path)

      let applet = FakeApplet()
      log.made.append(applet)
      return applet
    }

    let windows = WindowSet(
      visibleFrame: { _ in NSRect(x: 0, y: 0, width: 4000, height: 3000) },
      makeRoutedController: { identifier, applet in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingWith: applet,
          directories: .testing(), makeApplet: makeApplet
        ).detachFromRealScreen()
      },
      makeController: { identifier, directory in
        try MainWindowController(
          appearance: appearance, settings: store, identifier: identifier, startingIn: directory,
          directories: .testing(), makeApplet: makeApplet
        ).detachFromRealScreen()
      })
    self.windows = windows

    let declarations = [
      AppletTypeDeclaration(
        typeID: "viewer", displayName: "Viewer", symbolName: "doc.text",
        opens: [OpenedType("public.plain-text", rank: .owner)]),
      AppletTypeDeclaration(
        typeID: "terminal", displayName: "Terminal", symbolName: "terminal",
        opens: [OpenedType("public.folder", rank: .owner)]
          + (terminalAlsoOpensText ? [OpenedType("public.plain-text", rank: .alternate)] : [])),
      AppletTypeDeclaration(
        typeID: "tabs", displayName: "Tabs", symbolName: "globe",
        opens: [OpenedType("com.adobe.pdf", rank: .owner)]),
    ]

    var factories: [String: AppletSourceFactory] = [:]
    let box = RoutedBox()
    self.box = box

    for id in ["viewer", "terminal"] {
      factories[id] = { source, start in
        box.entries.append((source.url, start))

        let applet = FakeApplet()
        applet.title = id
        applet.currentDirectory = start
        box.made.append(applet)
        return applet
      }
    }

    let prepareLog = PrepareLog()
    self.prepareLog = prepareLog

    // A factory for the tab type is never used, since the type has a preparation.
    factories["tabs"] = { _, _ in
      box.factoryMisuse += 1
      return FakeApplet()
    }

    let preparations = [
      "tabs": AppletSourcePreparation(
        prepare: { file, type, _, _ in
          let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
          prepareLog.record(file: file, type: type)

          if text.hasPrefix("refuse") {
            return .failure(PrepareFailure(message: "\(file.lastPathComponent) was refused."))
          }

          let question =
            text.hasPrefix("ask")
            ? OpenQuestion(
              title: "Open \(file.lastPathComponent)?", detail: "asks.", items: ["one", "two"],
              unlistedCount: 3, confirmTitle: "Open")
            : nil

          return .success(PreparedSource(payload: text, question: question))
        },
        complete: { prepared in
          prepareLog.recordComplete()
          return prepared
        },
        make: { prepared, file, start in
          let applet = FakeApplet()
          applet.title = prepared.payload as? String ?? "?"
          applet.currentDirectory = start
          box.entries.append((file, start))
          box.made.append(applet)
          return applet
        })
    ]

    opener = RoutedOpener(
      windows: windows, declarations: declarations, factories: factories,
      look: testLook(pathKind: pathKind), patience: patient, preparations: preparations,
      store: SavedChoiceStore(defaults: defaults),
      confirmBatch: { question, _ in
        box.asked.append(question.title)
        return box.approve
      },
      confirmPrepared: { [weak windows] question, window in
        box.asked.append(question.title)
        box.prepared.append(question)
        box.preparedWindows.append(window)
        box.panesWhenAsked.append(windows?.controllers.reduce(0) { $0 + $1.paneIDs.count } ?? 0)
        return box.approvePrepared
      })
  }

  let box: RoutedBox
  let prepareLog: PrepareLog

  func cleanUp() {
    for controller in windows.controllers { controller.window?.close() }

    testDefaults.discard()
    try? FileManager.default.removeItem(at: directory)
  }

  func textFile(_ name: String, in folder: URL? = nil) throws -> URL {
    let url = (folder ?? directory).appendingPathComponent(name)
    try Data("x".utf8).write(to: url)
    return url
  }

  /// A window with an ordinary first pane that reports another folder as its directory.
  func anchoredWindow(directory elsewhere: String = "/elsewhere") throws -> RouteAnchor {
    let controller = try windows.open()
    let first = try XCTUnwrap(log.made.last)
    first.currentDirectory = elsewhere
    return RouteAnchor(controller: controller, pane: controller.focusedPane)
  }
}

@MainActor
final class RoutedBox {
  var entries: [(file: URL, start: String)] = []
  var made: [FakeApplet] = []
  var asked: [String] = []
  var approve = true

  /// The questions a preparation asked, the window each hung from, and how many panes the windows
  /// held while each was up.
  var prepared: [CloseConfirmation] = []
  var preparedWindows: [NSWindow?] = []
  var panesWhenAsked: [Int] = []
  var approvePrepared = true

  /// Calls of a factory that a preparation should have replaced.
  var factoryMisuse = 0
}

/// What a preparation read, recorded from whatever thread it ran on.
final class PrepareLog: @unchecked Sendable {
  private let lock = NSLock()
  private var reads: [(file: URL, type: String, onMain: Bool)] = []

  func record(file: URL, type: String) {
    lock.withLock { reads.append((file, type, Thread.isMainThread)) }
  }

  private var completes: [Bool] = []

  func recordComplete() {
    lock.withLock { completes.append(Thread.isMainThread) }
  }

  /// How many times the complete step ran, and whether any run was on the main thread.
  var completed: Int { lock.withLock { completes.count } }
  var completedOnMain: Bool { lock.withLock { completes.contains(true) } }

  var files: [URL] { lock.withLock { reads.map(\.file) } }
  var types: [String] { lock.withLock { reads.map(\.type) } }
  var ranOnMain: Bool { lock.withLock { reads.contains { $0.onMain } } }
}

/// The placement that opens a new pane for each file, with no walk. A program's open and a terminal
/// click use it. The user's opens walk, and `NearestOpenTests` proves them.
@MainActor
final class RoutedOpenerTests: XCTestCase {
  private func makeFixture() throws -> RoutingFixture {
    let fixture = try RoutingFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  // MARK: Placement beside the anchor

  /// Catches a routed pane that lands in another window, replaces the anchor's source, or starts
  /// in the anchor's folder. The anchor reports another folder, and the file's folder wins.
  func testASourceWithNoFileToReadKeepsWhy() async throws {
    let fixture = try makeFixture()
    let file = try fixture.textFile("a.txt")
    let reads = DriveReads()

    // The fixture's look of a shown path refuses it.
    let refused = fixture.opener.source(
      for: file, facts: FileFacts(kind: .regularFile, type: nil, targetExtension: "txt"),
      shown: true)
    let folder = fixture.opener.source(
      for: fixture.directory, facts: FileFacts(kind: .folder, type: nil, targetExtension: ""))

    for (source, why) in [
      (refused, RouteRefusal.nothingThere.message(for: file)),
      (folder, RefusedSource.folder(fixture.directory).localizedDescription),
    ] {
      do {
        try await reads.read(source, as: .view) { _, _ in XCTFail("a body ran") }
        XCTFail("the read did not fail")
      } catch {
        XCTAssertEqual(error.localizedDescription, why)
      }
    }
  }

  func testARoutedFileSplitsBesideTheAnchorAndStartsInItsOwnFolder() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let original = try XCTUnwrap(anchor.controller.paneArea.applet(for: anchor.pane))
    let file = try fixture.textFile("a.txt")

    let report = await fixture.opener.open([file], from: anchor)

    XCTAssertEqual(fixture.windows.controllers.count, 1)
    XCTAssertEqual(anchor.controller.paneIDs.count, 2)
    XCTAssertTrue(anchor.controller.paneArea.applet(for: anchor.pane) === original)
    XCTAssertEqual(report.opened.count, 1)
    XCTAssertTrue(report.opened[0].controller === anchor.controller)
    XCTAssertEqual(fixture.box.entries.map(\.start), [fixture.directory.path])
    XCTAssertEqual(fixture.box.entries.map(\.file), [file])
    XCTAssertEqual(anchor.controller.focusedPane, report.opened[0].pane)
  }

  /// Catches a routed pane that joins a group a controller owns. The anchor is a member of a
  /// group, and the routed pane lands beside it but outside the membership, with no control.
  func testARoutedSplitNeverJoinsAControllerGroup() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let owner = GroupOwner(connection: 41)

    let member = try XCTUnwrap(
      anchor.controller.openPane(
        .terminalShell, typeID: "fake", axis: .row, from: anchor.pane, directory: nil,
        owner: owner, access: .disconnected))

    XCTAssertEqual(anchor.controller.owner(of: member), owner)

    let report = await fixture.opener.open(
      [try fixture.textFile("a.txt")],
      from: RouteAnchor(controller: anchor.controller, pane: member))

    let created = try XCTUnwrap(report.opened.first?.pane)

    XCTAssertNil(anchor.controller.owner(of: created))
    XCTAssertFalse(
      anchor.controller.paneArea.tree.groups.contains { $0.members.contains(created) })
    XCTAssertEqual(anchor.controller.control(of: created).access, .disconnected)
  }

  /// Catches a window whose panes start in a group, or with an owner, before any controller asked.
  func testNoControllerOwnsAGroupYet() throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()

    XCTAssertNil(anchor.controller.owner(of: anchor.pane))
    XCTAssertTrue(anchor.controller.paneArea.tree.groups.isEmpty)
  }

  // MARK: New windows

  /// Catches a routed window that starts a shell beside the routed pane, or takes a directory from
  /// another window. The factory is never called for the window's first pane.
  func testANewWindowHoldsOnlyTheRoutedPaneAndInheritsNoDirectory() async throws {
    let fixture = try makeFixture()
    let other = try fixture.anchoredWindow(directory: "/active/window")
    let madeBefore = fixture.log.made.count
    let requestedBefore = fixture.log.requested.count

    let report = await fixture.opener.open([try fixture.textFile("a.txt")], from: nil)

    let controller = try XCTUnwrap(report.opened.first?.controller)
    XCTAssertFalse(controller === other.controller)
    XCTAssertEqual(fixture.windows.controllers.count, 2)
    XCTAssertEqual(controller.paneIDs.count, 1)
    XCTAssertEqual(fixture.log.made.count, madeBefore)
    XCTAssertEqual(fixture.log.requested.count, requestedBefore)
    XCTAssertEqual(fixture.box.entries.map(\.start), [fixture.directory.path])
  }

  /// Catches a folder routed to the terminal that opens a shell and then the folder. The routed
  /// pane is the window's only pane and starts in the folder.
  func testAFolderOpensANewTerminalPaneAtTheFolder() async throws {
    let fixture = try makeFixture()
    let folder = fixture.directory.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let report = await fixture.opener.open([folder], from: nil)

    XCTAssertEqual(report.opened.first?.controller.paneIDs.count, 1)
    XCTAssertEqual(fixture.box.entries.map(\.start), [folder.path])
    XCTAssertEqual(fixture.log.made.count, 0)
  }

  /// Catches a split into a window with a sheet attached. The sheet holds the window's attention,
  /// so the file opens in a new window.
  func testAWindowWithASheetCountsAsHavingNoRoom() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let window = try XCTUnwrap(anchor.controller.window)
    window.orderFrontRegardless()

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.beginSheet(sheet, completionHandler: nil)
    XCTAssertNotNil(window.attachedSheet)

    let report = await fixture.opener.open([try fixture.textFile("a.txt")], from: anchor)

    XCTAssertEqual(anchor.controller.paneIDs.count, 1)
    XCTAssertEqual(fixture.windows.controllers.count, 2)
    XCTAssertFalse(report.opened[0].controller === anchor.controller)
  }

  /// Catches a split forced into a window with no room. Panes fill the window, and the next file
  /// opens in a new window.
  func testAFileThatFindsNoRoomOpensInANewWindow() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()

    while anchor.controller.placeRoutedInLargestPane(FakeApplet()) != nil {}
    let full = anchor.controller.paneIDs.count

    let report = await fixture.opener.open([try fixture.textFile("a.txt")], from: anchor)

    XCTAssertEqual(anchor.controller.paneIDs.count, full)
    XCTAssertEqual(fixture.windows.controllers.count, 2)
    XCTAssertFalse(report.opened[0].controller === anchor.controller)
  }

  // MARK: Batches

  /// Catches a batch of exactly the threshold that asks, a batch above it that does not, and a
  /// declined question that opens anyway. The route owns the question, so every entry point asks.
  func testOnlyABatchAboveTheThresholdAsksAndADeclineOpensNothing() async throws {
    let fixture = try makeFixture()
    let limit = RoutedOpener.confirmationThreshold
    XCTAssertEqual(limit, 10)

    let atLimit = try (0..<limit).map { try fixture.textFile("at\($0).txt") }
    await fixture.opener.open(atLimit, from: nil)

    XCTAssertTrue(fixture.box.asked.isEmpty)
    XCTAssertEqual(fixture.box.entries.count, limit)

    let over = try (0...limit).map { try fixture.textFile("over\($0).txt") }
    fixture.box.approve = false
    let declined = await fixture.opener.open(over, from: nil)

    XCTAssertEqual(fixture.box.asked, ["Open \(limit + 1) files?"])
    XCTAssertTrue(declined.opened.isEmpty)
    XCTAssertEqual(fixture.box.entries.count, limit)

    fixture.box.approve = true
    await fixture.opener.open(over, from: nil)

    XCTAssertEqual(fixture.box.entries.count, limit + limit + 1)
  }

  /// Catches a batch that splits the anchor's window, or leaves a file out. A batch that does not
  /// walk, which is a program's, opens in one new window, and each file splits the largest pane
  /// there. The user's batch walks, which `NearestOpenTests` proves.
  func testABatchOpensInOneNewWindowSplittingTheLargestPane() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let files = try (1...3).map { try fixture.textFile("f\($0).txt") }

    let report = await fixture.opener.open(files, from: anchor)

    XCTAssertEqual(anchor.controller.paneIDs.count, 1)
    XCTAssertEqual(fixture.windows.controllers.count, 2)

    let batch = try XCTUnwrap(report.opened.first?.controller)
    XCTAssertEqual(batch.paneIDs.count, 3)
    XCTAssertTrue(report.opened.allSatisfy { $0.controller === batch })
    XCTAssertEqual(report.opened.map(\.file), files)
  }

  /// Catches the choice of the largest pane. After one split of a window the two panes are equal,
  /// so the first in reading order is chosen. After that split the third pane is smaller, and the
  /// next split goes to a larger one.
  func testLargestPaneIsTheOneWithTheMostArea() throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let controller = anchor.controller

    XCTAssertEqual(controller.largestPane(), anchor.pane)

    let second = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row, from: anchor.pane))
    XCTAssertEqual(controller.largestPane(), anchor.pane)

    let third = try XCTUnwrap(controller.openPane(.terminalShell, axis: .row, from: anchor.pane))
    XCTAssertEqual(controller.largestPane(), second)
    XCTAssertNotEqual(third, second)
  }

  /// Catches a batch that stops halfway or drops files when a window fills. The files that find no
  /// room go to a further new window.
  func testABatchThatFillsItsWindowContinuesInAFurtherWindow() async throws {
    let fixture = try makeFixture()

    var capacity = 0
    let probe = try fixture.windows.open()
    while probe.placeRoutedInLargestPane(FakeApplet()) != nil { capacity += 1 }
    probe.window?.close()
    let windowsBefore = fixture.windows.controllers.count

    let files = try (0...(capacity + 1)).map { try fixture.textFile("f\($0).txt") }

    let report = await fixture.opener.open(files, from: nil)

    XCTAssertEqual(report.opened.count, files.count)
    XCTAssertEqual(Set(report.opened.map { ObjectIdentifier($0.controller) }).count, 2)
    XCTAssertEqual(fixture.windows.controllers.count, windowsBefore + 2)
  }

  // MARK: Refusals

  /// Catches a refusal that names neither the file nor its type.
  func testARefusedFileIsPostedByNameAndType() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let file = fixture.directory.appendingPathComponent("a.bin")
    try Data("x".utf8).write(to: file)

    let report = await fixture.opener.open([file], from: anchor)

    XCTAssertTrue(report.opened.isEmpty)
    XCTAssertEqual(anchor.controller.paneIDs.count, 1)

    let text = try XCTUnwrap(anchor.controller.statusCenter.history.last?.text)
    XCTAssertTrue(text.contains("a.bin"))
    XCTAssertTrue(text.contains(try XCTUnwrap(UTType(filenameExtension: "bin")?.identifier)))
  }

  /// Catches a batch that posts one message for every failure. The good file still opens.
  func testManyFailuresMakeOneSummaryMessage() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let good = try fixture.textFile("good.txt")

    var files = [good]
    for index in 0..<5 {
      files.append(fixture.directory.appendingPathComponent("missing\(index).txt"))
    }

    let before = anchor.controller.statusCenter.history.count
    let report = await fixture.opener.open(files, from: anchor)

    XCTAssertEqual(report.opened.count, 1)
    XCTAssertEqual(report.failures.count, 5)
    XCTAssertEqual(anchor.controller.statusCenter.history.count, before + 1)

    let text = try XCTUnwrap(anchor.controller.statusCenter.history.last?.text)
    XCTAssertTrue(text.contains("5 of 6 files were not opened"))
    XCTAssertTrue(text.contains("And 2 more."))
  }

  /// Catches an equal tie that the opener settles silently. With no chooser the file is refused.
  func testWithNoChooserATieIsRefusedAndNeverPicked() async throws {
    let fixture = try makeFixture()
    let tied = [
      AppletTypeDeclaration(
        typeID: "one", displayName: "One", symbolName: "doc",
        opens: [OpenedType("public.plain-text", rank: .owner)]),
      AppletTypeDeclaration(
        typeID: "two", displayName: "Two", symbolName: "doc",
        opens: [OpenedType("public.plain-text", rank: .owner)]),
    ]

    let opener = RoutedOpener(
      windows: fixture.windows, declarations: tied,
      factories: ["one": { _, _ in FakeApplet() }, "two": { _, _ in FakeApplet() }],
      look: testLook(), patience: patient,
      store: SavedChoiceStore(defaults: fixture.defaults))

    let report = await opener.open([try fixture.textFile("a.txt")], from: nil)

    XCTAssertTrue(report.opened.isEmpty)
    XCTAssertEqual(fixture.windows.controllers.count, 0)
    XCTAssertTrue(report.failures[0].contains("more than one applet"))
  }

  // MARK: Saved choices

  /// Catches routing that acts on a stored value this build cannot read, or that writes to the
  /// store. The terminal claims plain text as an alternate, so a readable choice for it moves the
  /// file, and the last case proves the test can see a choice act.
  func testRoutingNeverActsOnAStoredChoiceItCannotRead() async throws {
    let fixture = try RoutingFixture(terminalAlsoOpensText: true)
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    let file = try fixture.textFile("a.txt")

    let cases: [(String, Any, String)] = [
      ("a number", 42, "viewer"), ("an empty string", "", "viewer"),
      ("a dictionary", ["applet": "terminal"], "viewer"),
      ("a readable choice", "terminal", "terminal"),
    ]

    for (label, value, expected) in cases {
      let stored: [String: Any] = ["public.plain-text": value, "public.json": ["x": 1]]
      fixture.defaults.set(stored, forKey: SavedChoiceStore.defaultsKey)

      let report = await fixture.opener.open([file], from: nil)

      XCTAssertEqual(report.opened.count, 1, label)
      XCTAssertEqual(fixture.box.made.last?.title, expected, label)
      XCTAssertEqual(
        fixture.defaults.dictionary(forKey: SavedChoiceStore.defaultsKey) as NSDictionary?,
        stored as NSDictionary, label)
    }
  }

  /// The alert the Open With chooser would show for the file, built from the model the opener
  /// hands its presenter.
  private func openWithAlert(_ fixture: RoutingFixture, for file: URL) async throws -> NSAlert {
    var alert: NSAlert?

    await fixture.opener.openWithChoice(file, from: nil) { model, _ in
      alert = OpenWithChooser(model: model).makeAlert()
      return .cancelled
    }

    return try XCTUnwrap(alert)
  }

  /// Catches a chooser that says nothing when the stored choice names an applet that no longer
  /// declares the type, or that says so when the applet still does. Only the router's candidates
  /// tell the two apart.
  func testOpenWithSaysAChoiceForAnAppletThatNoLongerDeclaresTheTypeIsNotUsed() async throws {
    let line = "This version of uniterm does not use it."

    let lapsed = try makeFixture()
    lapsed.defaults.set(["public.plain-text": "terminal"], forKey: SavedChoiceStore.defaultsKey)
    let stale = try await openWithAlert(lapsed, for: try lapsed.textFile("a.txt"))

    XCTAssertTrue(stale.informativeText.contains(line), stale.informativeText)
    XCTAssertEqual(stale.buttons.map(\.title).last, "Clear Saved Choice")

    let declaring = try RoutingFixture(terminalAlsoOpensText: true)
    addTeardownBlock { @MainActor in declaring.cleanUp() }
    declaring.defaults.set(["public.plain-text": "terminal"], forKey: SavedChoiceStore.defaultsKey)
    let used = try await openWithAlert(declaring, for: try declaring.textFile("a.txt"))

    XCTAssertFalse(used.informativeText.contains(line), used.informativeText)
    XCTAssertEqual(used.buttons.map(\.title).last, "Clear Saved Choice")
  }

  /// Catches an Open With that refuses the file, or reports a save as done, when the whole stored
  /// value cannot be read. When the value is unreadable from the start the chooser already says
  /// so, and nothing is posted. When it becomes unreadable while the chooser is up, one notice
  /// says the choice was not saved. Either way the file opens and the value stays as stored.
  func testOpenWithOpensTheFileAndNeverReportsASaveThatWroteNothing() async throws {
    let key = SavedChoiceStore.defaultsKey

    for late in [false, true] {
      let fixture = try makeFixture()
      let anchor = try fixture.anchoredWindow()
      let file = try fixture.textFile("a.txt")
      fixture.defaults.set(late ? ["public.json": "data"] : ["garbage"], forKey: key)

      let before = anchor.controller.statusCenter.history.count
      var saved: String?

      let report = await fixture.opener.openWithChoice(file, from: anchor) { model, _ in
        // The user ticks the checkbox whenever the chooser enables it.
        model.alwaysUse = model.canSaveChoice

        if late {
          fixture.defaults.set(["garbage"], forKey: key)
        }

        let outcome = model.confirm()
        saved = model.savedAppletTypeID
        return outcome
      }

      XCTAssertEqual(report.opened.count, 1, "late: \(late)")
      XCTAssertTrue(report.failures.isEmpty, "late: \(late)")
      XCTAssertNil(saved, "late: \(late)")
      XCTAssertEqual(fixture.defaults.array(forKey: key) as? [String], ["garbage"], "late: \(late)")

      let posted = anchor.controller.statusCenter.history.dropFirst(before).map(\.text)
      XCTAssertEqual(
        posted,
        late
          ? [
            "Your choice for public.plain-text files was not saved. This version of uniterm "
              + "cannot read what is stored for saved Open With choices."
          ] : [],
        "late: \(late)")
    }
  }

  /// Catches a window opened by the routed path that borrows the active window's directory.
  func testWindowSetOpensARoutedWindowWithoutADirectory() throws {
    let fixture = try makeFixture()
    _ = try fixture.anchoredWindow(directory: "/active/window")
    let requested = fixture.log.requested

    let applet = FakeApplet()
    let controller = try fixture.windows.open(routing: applet)

    XCTAssertEqual(fixture.log.requested.count, requested.count)
    XCTAssertTrue(controller.paneArea.applet(for: controller.focusedPane) === applet)
  }

  // MARK: Prepared types

  private func tabFile(_ fixture: RoutingFixture, _ name: String, _ text: String) throws -> URL {
    let url = fixture.directory.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  /// Catches a prepared file read on the main thread, a factory that reads the file itself, or a
  /// pane that lands anywhere but beside the anchor. The read runs off the main actor with the
  /// file's system type, and the pane is made from what it read.
  func testAPreparedFileIsReadOffTheMainThreadAndMadeFromWhatWasRead() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let file = try tabFile(fixture, "set.pdf", "contents")

    let report = await fixture.opener.open([file], from: anchor)

    XCTAssertEqual(fixture.prepareLog.files, [file])
    XCTAssertEqual(fixture.prepareLog.types, ["com.adobe.pdf"])
    XCTAssertFalse(fixture.prepareLog.ranOnMain, "the read ran on the main thread")
    XCTAssertEqual(fixture.box.made.map(\.title), ["contents"])
    XCTAssertEqual(fixture.box.factoryMisuse, 0)
    XCTAssertTrue(report.opened.first?.controller === anchor.controller)
    XCTAssertEqual(anchor.controller.paneIDs.count, 2)
  }

  /// Catches a pane that exists before its question is answered, or one made after a cancel. The
  /// question is asked while the window still holds only the anchor. A cancel makes nothing, posts
  /// nothing, and never runs the complete step. A confirm runs it off the main thread and makes
  /// the pane.
  func testAPreparedQuestionAsksBeforeAnyPaneAndACancelMakesNone() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let file = try tabFile(fixture, "big.pdf", "ask")
    let history = anchor.controller.statusCenter.history.count

    fixture.box.approvePrepared = false

    let cancelled = await fixture.opener.open([file], from: anchor)

    XCTAssertEqual(fixture.box.prepared.map(\.title), ["Open big.pdf?"])
    XCTAssertEqual(fixture.box.panesWhenAsked, [1])
    XCTAssertTrue(fixture.box.preparedWindows.first ?? nil === anchor.controller.window)
    XCTAssertTrue(cancelled.opened.isEmpty)
    XCTAssertTrue(fixture.box.made.isEmpty)
    XCTAssertEqual(anchor.controller.paneIDs.count, 1)
    XCTAssertEqual(anchor.controller.statusCenter.history.count, history)
    XCTAssertEqual(fixture.prepareLog.completed, 0, "a cancelled open ran its complete step")

    fixture.box.approvePrepared = true

    let confirmed = await fixture.opener.open([file], from: anchor)

    XCTAssertEqual(confirmed.opened.count, 1)
    XCTAssertEqual(anchor.controller.paneIDs.count, 2)
    XCTAssertEqual(fixture.prepareLog.completed, 1)
    XCTAssertFalse(fixture.prepareLog.completedOnMain, "the complete step ran on the main thread")
  }

  /// Catches a prepared question asked before the batch question, or one an approved program
  /// skips. A batch of 11 files asks the batch question first, then one question for each prepared
  /// file that asks, in order. A program whose approval named the count skips only the batch one.
  func testABatchAsksItsQuestionFirstThenEachPreparedFilesOwn() async throws {
    let fixture = try makeFixture()
    let files =
      try [tabFile(fixture, "a.pdf", "ask"), tabFile(fixture, "b.pdf", "quiet")]
      + (0..<8).map { try fixture.textFile("t\($0).txt") } + [tabFile(fixture, "c.pdf", "ask")]

    await fixture.opener.open(files, from: nil)

    XCTAssertEqual(fixture.box.asked, ["Open 11 files?", "Open a.pdf?", "Open c.pdf?"])
    XCTAssertEqual(fixture.box.made.count, 11)

    fixture.box.asked = []

    await fixture.opener.open(files, from: nil, options: .approvedProgram)

    XCTAssertEqual(fixture.box.asked, ["Open a.pdf?", "Open c.pdf?"])
  }

  /// Catches a refused file that opens a pane, or whose refusal says nothing.
  func testAPreparedRefusalIsPostedAndMakesNothing() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let file = try tabFile(fixture, "bad.pdf", "refuse")

    let report = await fixture.opener.open([file], from: anchor)

    XCTAssertTrue(report.opened.isEmpty)
    XCTAssertEqual(anchor.controller.paneIDs.count, 1)
    XCTAssertEqual(anchor.controller.statusCenter.history.last?.text, "bad.pdf was refused.")
  }

  /// Catches a path that makes a prepared type's pane without the read and the question. The
  /// plain factory is never used, even when one is registered.
  func testAPreparedTypeNeverOpensThroughAPlainFactory() throws {
    let fixture = try makeFixture()
    let file = try tabFile(fixture, "set.pdf", "x")

    XCTAssertThrowsError(
      try fixture.opener.makeApplet(
        for: SourceFile(file), typeID: "tabs", startDirectory: "/")
    ) { XCTAssertTrue($0 is NeedsPreparation) }

    XCTAssertTrue(fixture.opener.prepares("tabs"))
    XCTAssertFalse(fixture.opener.prepares("viewer"))
    XCTAssertEqual(fixture.box.factoryMisuse, 0)
  }

  /// Catches a type with no preparation that starts reading through one. A text file and a folder
  /// route as before, and nothing is prepared.
  func testATypeWithNoPreparationRoutesAsBefore() async throws {
    let fixture = try makeFixture()
    let folder = fixture.directory.appendingPathComponent("p", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    await fixture.opener.open([try fixture.textFile("a.txt"), folder], from: nil)

    XCTAssertTrue(fixture.prepareLog.files.isEmpty)
    XCTAssertTrue(fixture.box.prepared.isEmpty)
    XCTAssertEqual(fixture.box.made.map(\.title), ["viewer", "terminal"])
  }

  /// Catches a question that shows a file's or a page's text as it came. Each item is shortened
  /// to the address limit, then every control, format, and separator character in it and in the
  /// file's name is written out as its code point. Items past the list are counted.
  func testAPreparedQuestionEscapesAndShortensWhatItLists() {
    let long = "https://a.example/" + String(repeating: "x", count: 300)
    let question = OpenQuestion(
      title: "Open 20 tabs?", detail: "lists 20 tabs.",
      items: ["https://evil.example/\u{202E}gnp.exe", "line\nbreak", long], unlistedCount: 17,
      confirmTitle: "Open 20 Tabs")

    let shown = RoutedOpener.confirmation(
      for: question, file: URL(fileURLWithPath: "/tmp/odd\u{202E}name.uris"))

    XCTAssertEqual(shown.detail, "\u{201C}odd\\u{202E}name.uris\u{201D} lists 20 tabs.")
    XCTAssertEqual(shown.labels[0], "https://evil.example/\\u{202E}gnp.exe")
    XCTAssertEqual(shown.labels[1], "line\\u{A}break")
    XCTAssertEqual(shown.labels[2], String(long.prefix(200)) + "\u{2026}")
    XCTAssertEqual(shown.unlisted, 17)
    XCTAssertTrue(
      CloseDialog.listing(of: shown.labels, unlisted: shown.unlisted).hasSuffix("and 17 more"))
    XCTAssertTrue(
      CloseDialog.listing(of: Array(repeating: "x", count: 10), unlisted: 5)
        .hasSuffix("and 7 more"))
  }

  /// Catches a cut by characters, which lets one base letter with thousands of combining marks
  /// through whole, since it is one character. The cut counts Unicode scalars, so the listed item
  /// holds at most the limit and the ellipsis.
  func testAPreparedQuestionCutsAnItemByScalarsNotByCharacters() {
    let piled = "a" + String(repeating: "\u{0301}", count: 16_000)
    let question = OpenQuestion(
      title: "Open 16 tabs?", detail: "lists 16 tabs.", items: [piled], confirmTitle: "Open")

    let shown = RoutedOpener.confirmation(for: question, file: URL(fileURLWithPath: "/tmp/a.uris"))
    let label = shown.labels[0]

    XCTAssertEqual(label.unicodeScalars.count, RoutedOpener.questionAddressLimit + 1)
    XCTAssertTrue(label.hasSuffix("\u{2026}"))
    XCTAssertEqual(Array(label.unicodeScalars.prefix(2)), Array("a\u{0301}".unicodeScalars))
  }

  /// Catches an open with no window whose question waits for a window that never comes. With no
  /// window the question has none to hang from, so it shows app-modal, and a cancel makes nothing.
  func testWithNoWindowThePreparedQuestionAsksAppModalAndACancelMakesNothing() async throws {
    let fixture = try makeFixture()
    let file = try tabFile(fixture, "big.pdf", "ask")

    fixture.box.approvePrepared = false

    await fixture.opener.openNearest([file], from: nil)

    XCTAssertEqual(fixture.box.prepared.count, 1)
    XCTAssertNil(fixture.box.preparedWindows.first ?? nil)
    XCTAssertTrue(fixture.windows.controllers.isEmpty)
    XCTAssertTrue(fixture.box.made.isEmpty)
  }

  /// Catches a user's walk that skips a prepared file's read or its question, or a drop on a pane
  /// that opens its files one at a time. A drop is one batch from the pane it landed on: 11 files
  /// ask the batch question once, then the prepared file's own.
  func testADropOnAPaneIsOneBatchThatAsksFirstThenEachPreparedFile() async throws {
    let fixture = try makeFixture()
    let anchor = try fixture.anchoredWindow()
    let applet = try XCTUnwrap(anchor.controller.paneArea.applet(for: anchor.pane))
    let files =
      try (0..<10).map { try fixture.textFile("t\($0).txt") } + [tabFile(fixture, "a.pdf", "ask")]

    fixture.windows.routedOpener = fixture.opener

    let drop = try XCTUnwrap(anchor.controller.applet(applet, in: anchor.pane, openFiles: files))
    await drop.value

    XCTAssertEqual(fixture.box.asked.count, 2)
    XCTAssertEqual(fixture.box.asked.last, "Open a.pdf?")
    XCTAssertEqual(fixture.box.made.map(\.title).last, "ask")
  }
}
