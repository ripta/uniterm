import AppKit
import AppletFixtures
import AppletKit
import FileRouting
import LookupTestSupport
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import XCTest

@testable import WindowKit

/// A path-reading command and the pane list, through the window side of the host API as a script
/// reaches them. The fixture applet reads what the host opened. The package tests of the scoped
/// open and of shared dispatch prove each rule alone. These prove that the window wires the scope
/// into both, off the main thread, and that the pane list hides what a user's file would tell.
@MainActor
final class PathReadWindowTests: XCTestCase {
  private var base: URL!
  private var scope: ReadScope!

  override func setUpWithError() throws {
    base = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-pathread-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    for name in ["scope", "outside"] {
      try FileManager.default.createDirectory(
        at: base.appendingPathComponent(name), withIntermediateDirectories: true)
    }

    try Data("inside".utf8).write(to: base.appendingPathComponent("scope/a.txt"))
    try Data("secret".utf8).write(to: base.appendingPathComponent("outside/s.txt"))

    scope = try ReadScope(directories: [base.appendingPathComponent("scope").path])

    let folder = base!

    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
  }

  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    fixture.windows.scopedOpener = WindowScripting.scopedOpener(over: liveLookupPool())
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func pathsPane(
    _ controller: MainWindowController
  ) throws -> (pane: NodeID, applet: PathsFixture) {
    let pane = try XCTUnwrap(
      controller.openPane(
        .hosted(typeID: PathsFixture.typeID), axis: .row, from: controller.focusedPane))

    controller.enableRemoteControl(controller.focusedPane)
    controller.enableRemoteControl(pane)

    return (pane, try XCTUnwrap(controller.paneArea.applet(for: pane) as? PathsFixture))
  }

  private func read(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, _ pane: NodeID, _ path: String,
    access: @escaping @MainActor () -> ReadAccess
  ) async throws -> ScriptValue {
    let caller = ScriptCaller(
      connection: 1, window: controller.scriptWindowID, pane: controller.focusedPane)

    return try await fixture.scripting.sendCommand(
      to: fixture.windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)),
      appletType: PathsFixture.typeID, schemaVersion: ScriptSchemaVersion(major: 0),
      command: "read-file", arguments: #"{"path":\#(try Self.json(path))}"#, caller: caller,
      access: access, budget: .testing, stillAllowed: {})
  }

  private static func json(_ text: String) throws -> String {
    String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
  }

  /// Catches a read that does not reach the applet, and a refusal that tells what the path is. A
  /// file in the scope reads. A file outside, a missing one, and a caller with no power all fail
  /// with one refusal.
  func testACommandReadsInsideTheScopeAndRefusesEverythingElseAlike() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, _) = try pathsPane(controller)
    let granted = ReadAccess(scope: scope)

    let value = try await read(fixture, controller, pane, base.path + "/scope/a.txt") { granted }

    XCTAssertEqual(value, .record(["text": .string("inside")]))

    var texts: Set<String> = []

    for (path, access) in [
      (base.path + "/outside/s.txt", granted), (base.path + "/outside/none.txt", granted),
      (base.path + "/scope/a.txt", ReadAccess.none),
    ] {
      do {
        _ = try await read(fixture, controller, pane, path) { access }
        XCTFail("\(path) was read")
      } catch let error as ScriptCallError {
        XCTAssertEqual(error.kind, .refused)
        texts.insert(error.text)
      }
    }

    XCTAssertEqual(texts.count, 1, "\(texts)")
  }

  /// Catches a grant that ends while the command waits for its turn and still reads. The access is
  /// asked once to open and again at delivery, and the second answer holds nothing.
  func testAGrantRevokedBeforeDeliveryReadsNothing() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, applet) = try pathsPane(controller)
    var asked = 0
    let scope = self.scope!

    do {
      _ = try await read(fixture, controller, pane, base.path + "/scope/a.txt") {
        asked += 1

        return asked == 1 ? ReadAccess(scope: scope) : .none
      }
      XCTFail("the read ran")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
    }

    XCTAssertGreaterThanOrEqual(asked, 2)
    XCTAssertEqual(applet.lastArguments, [:])
  }

  /// Catches a pane list that tells a controller the name or folder of a user's file outside its
  /// scope. The pane is still listed, with empty titles and no directory. Terminals, panes with no
  /// file, and files inside the scope keep theirs.
  func testListPanesHidesTheTitlesOfFilesOutsideTheScope() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, applet) = try pathsPane(controller)
    let window = controller.scriptWindowID
    let caller = ScriptCaller(connection: 1, window: window, pane: controller.focusedPane)

    func fields(_ access: ReadAccess) throws -> [String: ScriptValue] {
      let listed = try fixture.scripting.listPanes(
        window: fixture.windows.windowIdentity(window), caller: caller, access: access)

      guard case .array(let panes) = listed else { throw XCTSkip("no list") }

      for case .record(let record) in panes
      where fixture.windows.pane(of: record["pane-id"]) == pane {
        return record
      }

      throw XCTSkip("the pane is not listed")
    }

    applet.userFileSource = base.path + "/outside/s.txt"

    let hidden = try fields(ReadAccess(scope: scope))

    XCTAssertEqual(hidden["title"], .string(""))
    XCTAssertNil(hidden["held-directory"])

    guard case .array(let tabs)? = hidden["tabs"], case .record(let tab)? = tabs.first else {
      return XCTFail("no tabs")
    }

    XCTAssertEqual(tab["title"], .string(""))
    XCTAssertEqual(hidden["applet"], .string(PathsFixture.typeID), "the applet type stays")

    applet.userFileSource = base.path + "/scope/a.txt"

    XCTAssertEqual(try fields(ReadAccess(scope: scope))["title"], .string("Paths fixture"))

    applet.userFileSource = nil

    XCTAssertEqual(try fields(.none)["title"], .string("Paths fixture"))

    applet.userFileSource = base.path + "/sent/42/x.md"

    XCTAssertEqual(
      try fields(ReadAccess(scope: nil, controllerSentRoot: base.path + "/sent"))["title"],
      .string("Paths fixture"), "content the caller sent is its own")
    XCTAssertEqual(try fields(.none)["title"], .string(""))
  }

  /// Catches a pane list that tells a controller a folder outside its scope through a pane that
  /// shows no file, such as a terminal that started beside a pane the controller is told nothing
  /// of. The pane is listed with empty titles and no directory. A tab in another folder is judged
  /// by its own. A pane with no folder at all keeps its title, and a caller with no reading power
  /// is told no folder.
  func testListPanesHidesTheFolderAndTitlesOfAPaneOutsideTheScope() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let window = controller.scriptWindowID
    let stand = FakeApplet()

    stand.title = "zsh in outside"
    stand.tabCount = 2
    stand.tabTitles = ["zsh in outside", "zsh in scope"]
    fixture.nextApplet = { stand }

    let pane = try XCTUnwrap(
      controller.openPane(.hosted(typeID: "fake"), axis: .row, from: controller.focusedPane))

    controller.enableRemoteControl(controller.focusedPane)
    controller.enableRemoteControl(pane)

    let caller = ScriptCaller(connection: 1, window: window, pane: controller.focusedPane)

    func fields(_ access: ReadAccess) throws -> [String: ScriptValue] {
      let listed = try fixture.scripting.listPanes(
        window: fixture.windows.windowIdentity(window), caller: caller, access: access)

      guard case .array(let panes) = listed else { throw XCTSkip("no list") }

      for case .record(let record) in panes
      where fixture.windows.pane(of: record["pane-id"]) == pane {
        return record
      }

      throw XCTSkip("the pane is not listed")
    }

    func tabTitles(_ record: [String: ScriptValue]) -> [ScriptValue?] {
      guard case .array(let tabs)? = record["tabs"] else { return [] }

      return tabs.map { if case .record(let tab) = $0 { tab["title"] } else { nil } }
    }

    let granted = ReadAccess(scope: scope)

    stand.currentDirectory = base.path + "/outside"
    stand.tabDirectories = [1: base.path + "/scope"]

    let hidden = try fields(granted)

    XCTAssertEqual(hidden["title"], .string(""))
    XCTAssertNil(hidden["held-directory"])
    XCTAssertEqual(tabTitles(hidden), [.string(""), .string("zsh in scope")])

    stand.currentDirectory = base.path + "/scope"
    stand.tabDirectories = [1: base.path + "/outside"]

    let shown = try fields(granted)

    XCTAssertEqual(shown["title"], .string("zsh in outside"))
    XCTAssertEqual(shown["held-directory"], .string(base.path + "/scope"))
    XCTAssertEqual(tabTitles(shown), [.string("zsh in outside"), .string("")])

    let powerless = try fields(.none)

    XCTAssertEqual(powerless["title"], .string(""))
    XCTAssertNil(powerless["held-directory"])

    stand.currentDirectory = nil
    stand.tabDirectories = [:]

    XCTAssertEqual(try fields(.none)["title"], .string("zsh in outside"), "no folder to keep back")
  }

  /// Catches a find whose title filter reads a title the caller may not see. A query for the name of
  /// a user's file outside the scope would then say whether the file is open. The pane is still
  /// found by any other filter, with an empty title, and the title matches once the file is inside
  /// the scope.
  func testAFindNeverMatchesATitleOfAFileOutsideTheScope() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, applet) = try pathsPane(controller)
    let caller = ScriptCaller(
      connection: 1, window: controller.scriptWindowID, pane: controller.focusedPane)

    func titles(_ access: ReadAccess, matching title: String?) throws -> [String] {
      let query = ScriptFindQuery(subject: .panes, applet: PathsFixture.typeID, title: title)

      guard
        case .array(let found) = try fixture.scripting.find(query, caller: caller, access: access)
      else { return [] }

      return found.compactMap {
        guard case .record(let record) = $0, fixture.windows.pane(of: record["pane-id"]) == pane,
          case .string(let text)? = record["title"]
        else { return nil }

        return text
      }
    }

    applet.userFileSource = base.path + "/outside/s.txt"

    XCTAssertEqual(try titles(ReadAccess(scope: scope), matching: "Paths fixture"), [])
    XCTAssertEqual(try titles(ReadAccess(scope: scope), matching: nil), [""])

    applet.userFileSource = base.path + "/scope/a.txt"

    XCTAssertEqual(
      try titles(ReadAccess(scope: scope), matching: "Paths fixture"), ["Paths fixture"])
  }

  /// Catches a run that declared the power and was allowed once being told nothing useful. Its
  /// refusal names its own grant, and differs from the uniform one, which stays the same for a
  /// caller outside its scope. The caller knows its own grant, so this is no probe.
  func testARunAllowedOnceIsToldItsGrantIsMissing() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, _) = try pathsPane(controller)
    let path = base.path + "/scope/a.txt"
    let notGranted = ReadAccess(scope: nil, isDeclaredButNotGranted: true)

    var kinds: [String] = []

    for access in [notGranted, ReadAccess.none, ReadAccess(scope: scope)] {
      do {
        let value = try await read(fixture, controller, pane, path) { access }

        kinds.append("read \(value)")
      } catch let error as ScriptCallError {
        kinds.append(error.text)
      }
    }

    XCTAssertTrue(kinds[0].contains("allowed the run once"), kinds[0])
    XCTAssertTrue(kinds[1].contains("cannot read that path"), kinds[1])
    XCTAssertNotEqual(kinds[0], kinds[1])
    XCTAssertTrue(kinds[2].hasPrefix("read"), kinds[2])
  }

  /// Catches a walk on a dead mount that parks another thread with every command. The opener
  /// blocks, as an open on a hung network volume does. A second command from the same connection
  /// is refused at once, as not checked and never as outside the scope, a walk of another
  /// connection still starts while the first is blocked, and the slot comes back when the walk
  /// returns. It cannot prove how many lookups the helper has out, only that the walk count per
  /// connection stays under the bound.
  func testACommandThatWaitsOnADriveShowsItInTheBannerWhereCancelEndsIt() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, _) = try pathsPane(controller)
    let router = RoutedOpener(
      windows: fixture.windows, declarations: [], factories: [:], look: testLook(),
      patience: {}, store: SavedChoiceStore(defaults: fixture.defaults),
      chooser: { _ in nil }, confirmBatch: { _, _ in false })
    fixture.windows.routedOpener = router
    defer { withExtendedLifetime(router) {} }

    let scripting = WindowScripting(
      windows: fixture.windows, directories: .testing(),
      scopedOpener: { _, _ in
        try? await Task.sleep(for: .seconds(20))

        return .failure(.unavailable)
      })
    let window = controller.scriptWindowID
    let path = base.path + "/scope/a.txt"
    let access = ReadAccess(scope: scope)

    let sent = Task {
      try await scripting.sendCommand(
        to: fixture.windows.target(ScriptPaneReference(window: window, pane: pane.rawValue)),
        appletType: PathsFixture.typeID, schemaVersion: ScriptSchemaVersion(major: 0),
        command: "read-file", arguments: #"{"path":\#(try Self.json(path))}"#,
        caller: ScriptCaller(connection: 1, window: window, pane: controller.focusedPane),
        access: { access }, budget: .testing, stillAllowed: {})
    }

    for _ in 0..<500 where controller.openWaits.waiting.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertEqual(controller.openWaits.waiting.map(\.name), ["a.txt"])

    controller.openWaits.cancelAll()

    do {
      _ = try await sent.value
      XCTFail("a cancelled command answered")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .refused)
      XCTAssertEqual(error.text, "The command was cancelled.")
    }
  }

  /// Catches a connection that keeps asking about one drive without bound.
  func testAConnectionCannotKeepMoreWalksRunningThanTheBound() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, _) = try pathsPane(controller)
    let gate = DispatchSemaphore(value: 0)
    let entered = DispatchSemaphore(value: 0)

    let inScope = WindowScripting.scopedOpener(over: liveLookupPool())

    let scripting = WindowScripting(
      windows: fixture.windows, directories: .testing(),
      scopedOpener: { path, scope in
        entered.signal()
        await held(by: gate, timeout: .seconds(5))

        return await inScope(path, scope)
      }, maxWalksPerCaller: 1)

    let access = ReadAccess(scope: scope)
    let path = base.path + "/scope/a.txt"
    let window = controller.scriptWindowID

    func waitFor(_ signal: DispatchSemaphore) async {
      await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
          signal.wait()
          continuation.resume()
        }
      }
    }

    func read(connection: UInt64) async throws -> ScriptValue {
      try await scripting.sendCommand(
        to: fixture.windows.target(ScriptPaneReference(window: window, pane: pane.rawValue)),
        appletType: PathsFixture.typeID, schemaVersion: ScriptSchemaVersion(major: 0),
        command: "read-file", arguments: #"{"path":\#(try Self.json(path))}"#,
        caller: ScriptCaller(connection: connection, window: window, pane: controller.focusedPane),
        access: { access }, budget: .testing, stillAllowed: {})
    }

    let first = Task { try await read(connection: 1) }

    await waitFor(entered)

    do {
      _ = try await read(connection: 1)
      XCTFail("a second walk ran beside the first")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .failed)
      XCTAssertTrue(error.text.contains("still being looked up"), error.text)
    }

    let other = Task { try await read(connection: 2) }

    await waitFor(entered)

    gate.signal()
    gate.signal()

    let firstValue = try await first.value
    let otherValue = try await other.value

    XCTAssertEqual(firstValue, .record(["text": .string("inside")]))
    XCTAssertEqual(
      otherValue, .record(["text": .string("inside")]), "another connection was held up")

    let again = Task { try await read(connection: 1) }

    await waitFor(entered)
    gate.signal()

    let againValue = try await again.value

    XCTAssertEqual(againValue, .record(["text": .string("inside")]), "the slot returns")
  }
}
