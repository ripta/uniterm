import AppKit
import AppletFixtures
import AppletKit
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import StatusKit
import XCTest

@testable import TextViewerApplet
@testable import WindowKit

/// A script's `open` and `send` on viewer panes, through the window side of the host API. The
/// package tests prove the shared tab pieces on a fixture. These prove that the window routes a
/// script to a tab by name, hands a pane's tabs to the program that made it, and keeps an `open`
/// from replacing a document.
@MainActor
final class ViewerOpenWindowTests: XCTestCase {
  private var base: URL!
  private var scope: ReadScope!

  override func setUp() async throws {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("uniterm-viewer-open-\(UUID().uuidString)", isDirectory: true)
      .resolvingSymlinksInPath()

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("# one".utf8).write(to: folder.appendingPathComponent("a.md"))
    try Data("# two".utf8).write(to: folder.appendingPathComponent("b.md"))

    base = folder
    scope = try ReadScope(directories: [folder.path])

    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
  }

  private func makeFixture() throws -> ExecPaneFixture {
    let fixture = try ExecPaneFixture()
    addTeardownBlock { @MainActor in fixture.cleanUp() }
    return fixture
  }

  private func viewerPane(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController
  ) throws -> (pane: NodeID, viewer: TextViewerApplet) {
    controller.openPane(.textViewer, axis: .row)

    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    return (pane, try XCTUnwrap(controller.paneArea.applet(for: pane) as? TextViewerApplet))
  }

  private func open(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController, _ pane: NodeID,
    _ file: String, budget: ProgramBudgetSource = .testing
  ) async throws -> ScriptValue {
    let caller = fixture.caller(controller, pane)

    return try await fixture.scripting.sendCommand(
      to: fixture.windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)),
      appletType: "text-viewer", schemaVersion: ScriptSchemaVersion(major: 0), command: "open",
      arguments: #"{"path":"\#(base.path)/\#(file)"}"#, caller: caller,
      access: { ReadAccess(scope: self.scope) }, budget: budget, stillAllowed: {})
  }

  private func failure(_ call: () async throws -> ScriptValue) async -> ScriptCallError? {
    do {
      _ = try await call()

      return nil
    } catch let error as ScriptCallError {
      return error
    } catch {
      XCTFail("a non-script error: \(error)")

      return nil
    }
  }

  /// Catches an open that leaves the placeholder's tab in place, a new tab that the opener does not
  /// own, and a reply that does not name the tab it made.
  func testAnOpenOnAnEmptyPaneMakesATabTheOpenerOwns() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, viewer) = try viewerPane(fixture, controller)
    let grant = WindowScripting.grant(of: fixture.caller(controller, pane))
    let placeholder = viewer.publishedTabs.first.id

    viewer.adoptFirstTab(for: grant)

    let reply = try await open(fixture, controller, pane, "a.md")

    guard case .record(let fields) = reply else { return XCTFail("open answered \(reply)") }

    let made = try XCTUnwrap(
      fixture.windows.tab(of: fields["tab-id"]), "the reply names no tab: \(fields)")

    XCTAssertNotEqual(made, placeholder)
    XCTAssertEqual(viewer.publishedTabs.all.map(\.id), [made])
    XCTAssertEqual(viewer.tabOwner(of: made), grant)
    XCTAssertNil(viewer.tabOwner(of: placeholder))
  }

  /// Catches an open that replaces the document a pane shows. A second open is refused with the
  /// reason, and the first file stays.
  func testAnOpenOnAPaneThatShowsAFileIsRefusedAndReplacesNothing() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, viewer) = try viewerPane(fixture, controller)

    viewer.adoptFirstTab(for: WindowScripting.grant(of: fixture.caller(controller, pane)))

    _ = try await open(fixture, controller, pane, "a.md")

    let shown = viewer.publishedTabs.first.id
    let error = await failure { try await open(fixture, controller, pane, "b.md") }

    XCTAssertEqual(error?.kind, .refused)
    XCTAssertEqual(error?.text, ViewerOpen.occupiedRefusal)
    XCTAssertEqual(viewer.publishedTabs.all.map(\.id), [shown])
    XCTAssertEqual(viewer.userFileSource(of: shown)?.hasSuffix("/a.md"), true)
  }

  /// Catches an open that adds a tab without spending an opening turn, which a program could use to
  /// open without limit.
  func testAnOpenPastTheOpeningBudgetIsRefusedAsRateLimited() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, viewer) = try viewerPane(fixture, controller)
    let source = ProgramBudgetSource(key: "drained", name: "drained", window: nil, pane: nil)

    viewer.adoptFirstTab(for: WindowScripting.grant(of: fixture.caller(controller, pane)))

    for _ in 0..<12 { fixture.windows.programBudgets.spend(.opening, for: source.key) }

    let error = await failure { try await open(fixture, controller, pane, "a.md", budget: source) }

    XCTAssertEqual(error?.kind, .rateLimited, "\(String(describing: error?.text))")
    XCTAssertTrue(viewer.holdsNothing, "a refused open changed the pane")
  }

  /// Catches a send that falls back to the selected tab. A send that names the pane and no tab is
  /// refused, and one that names a tab reaches that tab.
  func testASendToAViewerNeedsATab() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, viewer) = try viewerPane(fixture, controller)
    let caller = fixture.caller(controller, pane)

    viewer.adoptFirstTab(for: WindowScripting.grant(of: caller))

    let reference = ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)

    XCTAssertThrowsError(
      try fixture.scripting.prepareSend(to: fixture.windows.target(reference), caller: caller)
    ) { error in
      XCTAssertEqual((error as? ScriptCallError)?.kind, .badArgument)
    }

    let named = fixture.windows.target(
      window: controller.scriptWindowID, pane: pane, tab: viewer.publishedTabs.selected)
    let sent = try fixture.scripting.prepareSend(to: named, caller: caller)

    XCTAssertNotNil(sent.tab)
  }

  /// Catches a pane list that tells a program the title of a tab whose file is outside its read
  /// scope. Each tab is judged by its own file, and the pane's title follows the selected tab.
  func testAPaneListBlanksTheTitleOfATabOutsideTheReadScope() throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = try XCTUnwrap(
      controller.openPane(
        .hosted(typeID: TabbedViewerFixture.typeID), axis: .row, from: controller.focusedPane))

    controller.enableRemoteControl(controller.focusedPane)
    controller.enableRemoteControl(pane)

    let viewer = try XCTUnwrap(controller.paneArea.applet(for: pane) as? TabbedViewerFixture)
    let grant = WindowScripting.grant(of: fixture.caller(controller, controller.focusedPane))

    viewer.handOverTabs(to: grant)

    let inside = viewer.addTab(
      opening: base.appendingPathComponent("a.md"), startDirectory: "/", for: grant)
    let outside = viewer.addTab(
      opening: URL(fileURLWithPath: "/private/secret/s.md"), startDirectory: "/", for: grant)

    let listed = try fixture.scripting.listPanes(
      window: fixture.windows.windowIdentity(controller.scriptWindowID),
      caller: fixture.caller(controller, controller.focusedPane),
      access: ReadAccess(scope: scope))

    guard case .array(let panes) = listed else { return XCTFail("no pane list: \(listed)") }

    var titles: [AppletTabID: String] = [:]
    var paneTitle: String?

    for case .record(let record) in panes
    where fixture.windows.pane(of: record["pane-id"]) == pane {
      if case .string(let text)? = record["title"] { paneTitle = text }

      guard case .array(let tabs)? = record["tabs"] else { continue }

      for case .record(let tab) in tabs {
        guard let id = fixture.windows.tab(of: tab["tab-id"]),
          case .string(let text)? = tab["title"]
        else { continue }

        titles[id] = text
      }
    }

    XCTAssertEqual(titles[inside], "a.md")
    XCTAssertEqual(titles[outside], "", "a tab outside the scope names no file")
    XCTAssertEqual(paneTitle, "", "the pane's title follows the selected tab, which is outside")
  }

  /// Catches a tab search that tells a program the title of a tab whose file is outside its read
  /// scope. The search judges each tab by its own file, as the pane list does.
  func testAFindBlanksTheTitleOfATabOutsideTheReadScope() throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = try XCTUnwrap(
      controller.openPane(
        .hosted(typeID: TabbedViewerFixture.typeID), axis: .row, from: controller.focusedPane))

    controller.enableRemoteControl(controller.focusedPane)
    controller.enableRemoteControl(pane)

    let viewer = try XCTUnwrap(controller.paneArea.applet(for: pane) as? TabbedViewerFixture)
    let caller = fixture.caller(controller, controller.focusedPane)
    let grant = WindowScripting.grant(of: caller)

    viewer.handOverTabs(to: grant)

    let inside = viewer.addTab(
      opening: base.appendingPathComponent("a.md"), startDirectory: "/", for: grant)
    let outside = viewer.addTab(
      opening: URL(fileURLWithPath: "/private/secret/s.md"), startDirectory: "/", for: grant)

    let found = try fixture.scripting.find(
      ScriptFindQuery(subject: .tabs), caller: caller, access: ReadAccess(scope: scope))

    guard case .array(let results) = found else { return XCTFail("no results: \(found)") }

    var titles: [AppletTabID: String] = [:]

    for case .record(let record) in results {
      guard let id = fixture.windows.tab(of: record["tab-id"]),
        case .string(let text)? = record["title"]
      else { continue }

      titles[id] = text
    }

    XCTAssertEqual(titles[inside], "a.md")
    XCTAssertEqual(titles[outside], "", "a search names a file outside the scope")
  }

  /// Pins that the window list never carries the name of a file a pane shows. The window's title
  /// is fixed text, so a program outside a file's read scope learns nothing from it, whichever tab
  /// is selected.
  func testTheWindowListTitleNeverFollowsTheSelectedFile() throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let pane = try XCTUnwrap(
      controller.openPane(
        .hosted(typeID: TabbedViewerFixture.typeID), axis: .row, from: controller.focusedPane))

    controller.enableRemoteControl(controller.focusedPane)

    let viewer = try XCTUnwrap(controller.paneArea.applet(for: pane) as? TabbedViewerFixture)

    viewer.addTab(
      opening: URL(fileURLWithPath: "/private/secret/s.md"), startDirectory: "/", for: nil)

    let listed = try fixture.scripting.listWindows(
      caller: fixture.caller(controller, controller.focusedPane))

    guard case .array(let windows) = listed, case .record(let first)? = windows.first,
      case .string(let title)? = first["title"]
    else { return XCTFail("no window title in \(listed)") }

    XCTAssertFalse(title.contains("s.md"), title)
  }
}
