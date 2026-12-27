import AppKit
import AppletFixtures
import AppletKit
import ImageViewerApplet
import LookupTestSupport
import MapViewerApplet
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import SourceTestSupport
import StatusKit
import XCTest

@testable import MapViewerApplet
@testable import TextViewerApplet
@testable import WindowKit

/// A script's `open` and `send` on viewer panes, through the window side of the host API. The
/// package tests prove the shared tab pieces on a fixture. These prove that the window routes a
/// script to a tab by name, hands a pane's tabs to the program that made it, and keeps an `open`
/// from replacing a document: the text, image, and map viewers add a tab beside it.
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
    fixture.windows.scopedOpener = WindowScripting.scopedOpener(over: liveLookupPool())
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
    _ file: String, budget: ProgramBudgetSource = .testing, appletType: String = "text-viewer"
  ) async throws -> ScriptValue {
    let caller = fixture.caller(controller, pane)

    return try await fixture.scripting.sendCommand(
      to: fixture.windows.target(
        ScriptPaneReference(window: controller.scriptWindowID, pane: pane.rawValue)),
      appletType: appletType, schemaVersion: ScriptSchemaVersion(major: 0), command: "open",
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

  /// Catches an open that replaces the document a pane shows, or one that is refused on an occupied
  /// text pane. The second open adds a tab beside the file, owned by the opener and selected. The
  /// first file stays in its own tab.
  func testAnOpenOnAPaneThatShowsAFileAddsATabBesideIt() async throws {
    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, viewer) = try viewerPane(fixture, controller)
    let grant = WindowScripting.grant(of: fixture.caller(controller, pane))

    viewer.adoptFirstTab(for: grant)

    _ = try await open(fixture, controller, pane, "a.md")

    let shown = viewer.publishedTabs.first.id
    let reply = try await open(fixture, controller, pane, "b.md")

    guard case .record(let fields) = reply else { return XCTFail("open answered \(reply)") }

    let added = try XCTUnwrap(
      fixture.windows.tab(of: fields["tab-id"]), "the reply names no tab: \(fields)")

    XCTAssertEqual(viewer.publishedTabs.all.map(\.id), [shown, added])
    XCTAssertEqual(viewer.publishedTabs.selected, added)
    XCTAssertEqual(viewer.tabOwner(of: added), grant)
    XCTAssertEqual(viewer.userFileSource(of: shown)?.hasSuffix("/a.md"), true)
    XCTAssertEqual(viewer.userFileSource(of: added)?.hasSuffix("/b.md"), true)
  }

  private func mapPane(
    _ fixture: ExecPaneFixture, _ controller: MainWindowController
  ) throws -> (pane: NodeID, map: MapViewerApplet) {
    fixture.nextIsMap = true
    controller.openPane(.terminalShell, axis: .row)

    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    return (pane, try XCTUnwrap(controller.paneArea.applet(for: pane) as? MapViewerApplet))
  }

  private func writeCollection(_ name: String, _ text: String? = nil) throws {
    let body =
      text
      ?? #"{"type":"FeatureCollection","features":[{"type":"Feature","properties":{"name":"A"},"geometry":{"type":"Point","coordinates":[1,2]}}]}"#

    try Data(body.utf8).write(to: base.appendingPathComponent(name))
  }

  /// Catches a map open that replaces the file a pane shows, one that leaves the new tab unowned or
  /// unselected, and a reply that does not name the new tab. The second open adds a tab beside the
  /// first, owned by the opener and selected, and the first file stays in its own tab.
  func testAMapOpenOnAPaneThatShowsAFileAddsATabBesideIt() async throws {
    try writeCollection("a.geojson")
    try writeCollection("b.geojson")

    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)
    let grant = WindowScripting.grant(of: fixture.caller(controller, pane))

    map.adoptFirstTab(for: grant)

    _ = try await open(fixture, controller, pane, "a.geojson", appletType: "map-viewer")

    let shown = map.publishedTabs.selected
    let reply = try await open(fixture, controller, pane, "b.geojson", appletType: "map-viewer")

    guard case .record(let fields) = reply else { return XCTFail("open answered \(reply)") }

    let added = try XCTUnwrap(
      fixture.windows.tab(of: fields["tab-id"]), "the reply names no tab: \(fields)")

    XCTAssertEqual(map.publishedTabs.all.map(\.id), [shown, added])
    XCTAssertEqual(map.publishedTabs.selected, added)
    XCTAssertEqual(map.tabOwner(of: added), grant)
    XCTAssertEqual(map.userFileSource(of: shown)?.hasSuffix("/a.geojson"), true)
    XCTAssertEqual(map.userFileSource(of: added)?.hasSuffix("/b.geojson"), true)
  }

  /// Catches a map open of a file that cannot be read that leaves no tab, or one that drops the
  /// file the pane showed. The tab stays and shows the reason, and the first file keeps its tab.
  func testAMapOpenOfAFileThatFailsKeepsBothTabsAndShowsTheReason() async throws {
    try writeCollection("a.geojson")
    try writeCollection("broken.geojson", #"{ "type": "FeatureCollection", "#)

    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let (pane, map) = try mapPane(fixture, controller)

    _ = try await open(fixture, controller, pane, "a.geojson", appletType: "map-viewer")

    let shown = map.publishedTabs.selected
    let reply = try await open(
      fixture, controller, pane, "broken.geojson", appletType: "map-viewer")

    guard case .record(let fields) = reply else { return XCTFail("open answered \(reply)") }

    let added = try XCTUnwrap(fixture.windows.tab(of: fields["tab-id"]))

    await map.selected.untilSettled()

    XCTAssertEqual(map.publishedTabs.all.map(\.id), [shown, added])
    XCTAssertFalse(map.selected.statusNotices.isEmpty, "the failed tab says nothing about it")
    XCTAssertEqual(map.userFileSource(of: shown)?.hasSuffix("/a.geojson"), true)
  }

  /// Catches an image viewer open that is refused on a pane that shows an image, one that replaces
  /// the shown image, and one whose reply does not name the new tab. The package has no decoder
  /// helper here, so the files fail to decode. The pane starts with a file the user opened, which
  /// keeps its path whatever the decode does. The tab list, the owner, and the selection show what
  /// the open did. The package tests prove the placeholder rule for a tab that holds nothing.
  func testAnImageOpenOnAPaneThatShowsAnImageAddsATabBesideIt() async throws {
    try Data("not an image".utf8).write(to: base.appendingPathComponent("a.png"))
    try Data("not an image".utf8).write(to: base.appendingPathComponent("b.png"))

    let fixture = try makeFixture()
    let controller = try fixture.openWindow()
    let applet = try ImageViewerApplet.opening(
      base.appendingPathComponent("a.png"), startDirectory: base.path, directories: .testing(),
      sources: .testing())

    fixture.nextApplet = { applet }
    controller.openPane(.imageViewer, axis: .row)

    let pane = controller.focusedPane

    controller.enableRemoteControl(pane)

    let viewer = try XCTUnwrap(controller.paneArea.applet(for: pane) as? ImageViewerApplet)
    let grant = WindowScripting.grant(of: fixture.caller(controller, pane))
    let shown = viewer.publishedTabs.selected
    let reply: ScriptValue

    do {
      reply = try await open(fixture, controller, pane, "b.png", appletType: "image-viewer")
    } catch {
      return XCTFail("open failed with \(String(reflecting: error))")
    }

    guard case .record(let fields) = reply else { return XCTFail("open answered \(reply)") }

    let added = try XCTUnwrap(
      fixture.windows.tab(of: fields["tab-id"]), "the reply names no tab: \(fields)")

    XCTAssertEqual(viewer.publishedTabs.all.map(\.id), [shown, added])
    XCTAssertEqual(viewer.publishedTabs.selected, added)
    XCTAssertEqual(viewer.tabOwner(of: added), grant)
    XCTAssertNil(viewer.tabOwner(of: shown))
    XCTAssertEqual(viewer.userFileSource(of: shown), base.appendingPathComponent("a.png").path)
  }

  /// Pins that the map and image viewers both say they add a tab beside. Catches an open text that
  /// still tells a program the map works only on an empty pane, which it no longer does.
  func testTheMapAndImageViewersAddBesideInTheirOpenText() throws {
    func summary(of viewer: String, _ schema: AppletCommandSchema) throws -> String {
      try XCTUnwrap(
        schema.commands.first { $0.name == ViewerOpen.name }, "the \(viewer) viewer has no open"
      ).summary
    }

    let map = try summary(of: "map", MapViewerApplet.remoteSchema)

    XCTAssertTrue(map.contains("Adds the file as a new tab"), map)

    let image = try summary(of: "image", ImageViewerApplet.remoteSchema)

    XCTAssertTrue(image.contains("Adds the file as a new tab"), image)
    XCTAssertTrue(
      ViewerOpen.tabOpenRefusal(viewer: "text viewer", empty: "file", replacing: "send")
        .contains("Use open to add a file as a tab"))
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
    XCTAssertTrue(viewer.selected.holdsNothing, "a refused open changed the pane")
    XCTAssertEqual(viewer.tabCount, 1)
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
