import AppKit
import AppletKit
import ControllerPackage
import FileExplorerApplet
import FileRouting
import Foundation
import LookupPool
import LookupTestSupport
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import StatusKit
import XCTest

@testable import WindowKit

/// A viewer that adds a real tab for each file it is handed, and records who owns it, as the
/// viewers do.
@MainActor
final class FileTabApplet: FakeApplet, TabAdding {
  let sourceAdds = SourceAdds()
  private(set) var added: [(file: URL, caller: AppletCaller?)] = []

  init(typeID: String = "viewer") {
    super.init()
    self.typeID = typeID
  }

  @discardableResult
  func addTab(opening source: SourceFile, startDirectory: String, for caller: AppletCaller?)
    -> AppletTabID
  {
    let file = source.url
    added.append((file, caller))
    openTab()

    let tab = tabID(tabCount - 1)

    if let caller { tabOwners[tab] = caller }

    return tab
  }

  func addTab(behind source: SourceFile, startDirectory: String) -> AppletTabID {
    addTab(opening: source, startDirectory: startDirectory, for: nil)
  }
}

/// How many times the scoped open ran. It runs off the main thread.
final class ScopedOpenCount: @unchecked Sendable {
  private let lock = NSLock()
  private var seen = 0

  func record() { lock.withLock { seen += 1 } }

  var count: Int { lock.withLock { seen } }
}

/// What the tab file's preparation does, which runs off the main thread: the question it asks, and
/// a count of the reads and the completions it ran.
final class TabFileScript: @unchecked Sendable {
  private let lock = NSLock()
  private var asked: OpenQuestion?
  private var reads = 0
  private var completions = 0

  var question: OpenQuestion? {
    get { lock.withLock { asked } }
    set { lock.withLock { asked = newValue } }
  }

  func read() -> OpenQuestion? {
    lock.withLock {
      reads += 1
      return asked
    }
  }

  func complete() { lock.withLock { completions += 1 } }

  var readCount: Int { lock.withLock { reads } }
  var completeCount: Int { lock.withLock { completions } }
}

/// What the rig's router was asked, which a test reads to prove nothing was asked or made.
@MainActor
final class FileOpenRecord {
  var made: [(file: URL, typeID: String)] = []
  var chooserCalls = 0
  var confirmCalls = 0

  /// The questions a preparation asked, as the router showed them.
  var questions: [CloseConfirmation] = []

  /// The seconds since the user last pressed a key. Negative stands for a key press after whatever
  /// is asked about it.
  var secondsSinceKey: TimeInterval = 1000

  /// Answers a preparation's question. A test that acts while the question is up does it here.
  var answer: @MainActor () async -> Bool = { true }
}

/// A router and a read scope over a scripting fixture's windows, for a program's file opens.
///
/// The router's applets are fixtures, apart from a real File Explorer that claims folders below the
/// terminal. The terminal opens folders and never takes a file in place.
/// A viewer owns plain text and adds a tab for each file. Two applets own CSV equally, so the
/// router has no single winner. A page applet owns HTML, never takes a file in place, and loads a
/// page, so it stands in for the browser before the browser declares a file type. Types come from
/// the real type database, so the rig writes real files into a folder of its own.
@MainActor
final class FileOpenRig {
  let fixture: ScriptingFixture
  let opener: RoutedOpener
  let scripting: WindowScripting
  let record = FileOpenRecord()
  let handoff = RecordingHandoff()
  let opens = ScopedOpenCount()

  /// The File Explorer panes the router made, and how each explorer made from here on lists.
  private(set) var explorers: [FileExplorerApplet] = []
  var explorerLister: FolderLister

  /// What the tab file's preparation asks, and how many times it read a file and completed one.
  let tabFile = TabFileScript()
  let folder: URL

  /// The scope the program's path-read power holds, or nil for none.
  var scope: ReadScope?

  /// True when the program declared path-read and it does not stand.
  var readDeclaredOnly = false

  var powers: Set<ControllerPermission> = [.paneControl]
  var declared: Set<ControllerPermission> = [.paneControl]

  static let declarations = [
    AppletTypeDeclaration(
      typeID: "terminal", displayName: "Terminal", symbolName: "terminal",
      opens: [OpenedType("public.folder", rank: .owner)]),
    AppletTypeDeclaration(
      typeID: "viewer", displayName: "Viewer", symbolName: "doc",
      opens: [OpenedType("public.plain-text", rank: .owner)]),
    AppletTypeDeclaration(
      typeID: "table", displayName: "Table", symbolName: "tablecells",
      opens: [OpenedType("public.comma-separated-values-text", rank: .owner)]),
    AppletTypeDeclaration(
      typeID: "sheet", displayName: "Sheet", symbolName: "tablecells",
      opens: [OpenedType("public.comma-separated-values-text", rank: .owner)]),
    AppletTypeDeclaration(
      typeID: "page", displayName: "Page", symbolName: "globe",
      opens: [OpenedType("public.html", rank: .owner)]),
    AppletTypeDeclaration(
      typeID: "tabfile", displayName: "Tab File", symbolName: "globe",
      opens: [OpenedType("com.adobe.pdf", rank: .owner)]),
    FileExplorerApplet.typeDeclaration,
  ]

  init(on fixture: ScriptingFixture, in test: XCTestCase) throws {
    self.fixture = fixture
    explorerLister = FolderLister(looking: test.liveLookupPool())

    folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-file-open-\(UUID().uuidString)", isDirectory: true)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let record = record
    var factories: [String: AppletSourceFactory] = [:]

    for id in ["terminal", "viewer", "table", "sheet", "page"] {
      factories[id] = { source, _ in
        let file = source.url

        record.made.append((file, id))

        return id == "viewer" ? FileTabApplet() : Self.plain(id)
      }
    }

    // The tab file stands in for the browser's tab sets: it loads a page, its file is read before
    // any pane exists, and it may ask a question before the pane is made.
    let preparations = [
      "tabfile": AppletSourcePreparation(
        prepare: { [tabFile] _, _, _, _ in
          .success(PreparedSource(payload: 0, question: tabFile.read()))
        },
        complete: { [tabFile] prepared in
          tabFile.complete()
          return prepared
        },
        make: { _, file, _ in
          record.made.append((file, "tabfile"))
          return Self.plain("tabfile")
        })
    ]

    let explorerType = FileExplorerApplet.typeDeclaration.typeID
    var explorerFactory: AppletSourceFactory = { _, _ in FakeApplet() }
    factories[explorerType] = { file, start in try explorerFactory(file, start) }

    opener = RoutedOpener(
      windows: fixture.windows, declarations: Self.declarations, factories: factories,
      look: testLook(), patience: patient, now: { 0 },
      secondsSinceKey: { record.secondsSinceKey }, preparations: preparations,
      tabbedTypes: ["viewer", "table", "sheet", explorerType],
      pageLoadingTypes: ["page", "tabfile"],
      store: SavedChoiceStore(defaults: fixture.defaults),
      chooser: { _ in
        record.chooserCalls += 1
        return "table"
      },
      confirmBatch: { _, _ in
        record.confirmCalls += 1
        return true
      },
      confirmPrepared: { question, _ in
        record.questions.append(question)
        return await record.answer()
      },
      sheetSleeper: {}, handoff: handoff)

    fixture.windows.routedOpener = opener

    let opens = opens
    let scoped = WindowScripting.scopedOpener(over: test.liveLookupPool())

    scripting = WindowScripting(
      windows: fixture.windows, directories: fixture.directories,
      scopedOpener: { path, scope in
        opens.record()
        return await scoped(path, scope)
      })

    scope = try ReadScope(approved: [realFolder.path])

    explorerFactory = { [unowned self] source, _ in
      record.made.append((source.url, explorerType))

      return explorer(showing: source.url.path)
    }
  }

  /// A real explorer in `folder`, listed by `explorerLister`.
  func explorer(showing folder: String) -> FileExplorerApplet {
    let applet = FileExplorerApplet(
      showing: folder, home: fixture.directories.home, lister: explorerLister)
    explorers.append(applet)

    return applet
  }

  /// Saves File Explorer as the user's Open With choice for folders.
  func saveExplorerForFolders() {
    fixture.defaults.set(
      ["public.folder": FileExplorerApplet.typeDeclaration.typeID],
      forKey: SavedChoiceStore.defaultsKey)
  }

  /// An explorer pane in `folder` that the user made beside `pane`, in no group.
  func userExplorer(
    showing folder: URL, in controller: MainWindowController, beside pane: ScriptPaneReference
  ) throws -> (NodeID, FileExplorerApplet) {
    let applet = explorer(showing: folder.path)
    let make = fixture.makeReal

    fixture.makeReal = { _ in applet }
    defer { fixture.makeReal = make }

    let anchor = NodeID(rawValue: pane.pane)

    guard let created = controller.openPane(.fileExplorer, axis: .row, from: anchor) else {
      throw ScriptCallError.failed("the user's explorer did not open")
    }

    return (created, applet)
  }

  /// An explorer pane in `folder` that the caller's group owns, remote-controlled, beside `pane`.
  func ownedExplorer(showing folder: URL, beside pane: ScriptPaneReference) async throws -> (
    NodeID, FileExplorerApplet
  ) {
    let applet = explorer(showing: folder.path)
    let make = fixture.makeReal

    fixture.makeReal = { _ in applet }
    defer { fixture.makeReal = make }

    return (try await fixture.openOwned(beside: pane), applet)
  }

  private static func plain(_ typeID: String) -> FakeApplet {
    let applet = FakeApplet()
    applet.typeID = typeID
    return applet
  }

  func cleanUp() {
    for explorer in explorers { explorer.close() }

    try? FileManager.default.removeItem(at: folder)
  }

  /// The folder as the system names it, with every link resolved. Foundation's own resolver drops
  /// a leading `/private`, which the system keeps, so this asks the system.
  var realFolder: URL {
    guard let pointer = realpath(folder.path, nil) else { return folder }

    defer { free(pointer) }

    return URL(fileURLWithPath: String(cString: pointer), isDirectory: true)
  }

  /// Writes a file in the rig's folder and returns its real path.
  func file(_ name: String, _ contents: String = "synthetic\n") throws -> URL {
    let url = folder.appendingPathComponent(name)

    try Data(contents.utf8).write(to: url)

    return realFolder.appendingPathComponent(name)
  }

  /// Makes a folder in the rig's folder and returns its real path.
  func subfolder(_ name: String) throws -> URL {
    try FileManager.default.createDirectory(
      at: folder.appendingPathComponent(name, isDirectory: true),
      withIntermediateDirectories: true)

    return realFolder.appendingPathComponent(name, isDirectory: true)
  }

  var access: ReadAccess {
    ReadAccess(scope: scope, isDeclaredButNotGranted: scope == nil && readDeclaredOnly)
  }

  func open(
    _ url: URL, pane: ScriptTarget? = nil, as caller: ScriptCaller? = nil,
    budget: ProgramBudgetSource = .testing,
    access override: (@MainActor () -> ReadAccess)? = nil,
    stillAllowed: @escaping @MainActor () throws -> Void = {}
  ) async throws -> ScriptValue {
    try await scripting.openFile(
      path: url.path, pane: pane, caller: caller ?? fixture.caller,
      access: override ?? { [unowned self] in access },
      powers: { [unowned self] in powers }, declared: { [unowned self] in declared },
      budget: budget, stillAllowed: stillAllowed)
  }

  /// A viewer pane the caller owns, remote-controlled, beside `pane`.
  func ownedViewer(beside pane: ScriptPaneReference) async throws -> (NodeID, FileTabApplet) {
    let viewer = FileTabApplet()
    let make = fixture.make

    fixture.make = { viewer }
    defer { fixture.make = make }

    return (try await fixture.openOwned(beside: pane), viewer)
  }

  /// A viewer pane the user made beside `pane`. It is disconnected, and no program owns it.
  func userViewer(in controller: MainWindowController, beside pane: NodeID) throws -> (
    NodeID, FileTabApplet
  ) {
    let viewer = FileTabApplet()
    let make = fixture.make

    fixture.make = { viewer }
    defer { fixture.make = make }

    guard let created = controller.openPane(.textViewer, axis: .row, from: pane) else {
      throw ScriptCallError.failed("the user's viewer did not open")
    }

    return (created, viewer)
  }
}
