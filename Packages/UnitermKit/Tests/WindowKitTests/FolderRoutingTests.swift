import AppKit
import AppletKit
import LookupPool
import LookupTestSupport
import PaneModel
import ScriptHost
import ScriptWire
import SourceAccess
import XCTest

@testable import FileExplorerApplet
@testable import WindowKit

/// Where a folder goes, by the user's opens and by a program's, over real windows, a real router,
/// real folders, and a real File Explorer. The terminal is a fixture.
///
/// These cannot show the Open With chooser saving a choice, which `FileOpenUITests` does, or a
/// folder dropped on the Dock icon.
@MainActor
final class FolderRoutingTests: XCTestCase {
  private func makeRig() throws -> FileOpenRig {
    let fixture = ScriptingFixture(
      declarations: ScriptingFixture.declarations + [FileExplorerApplet.typeDeclaration])
    let rig = try FileOpenRig(on: fixture, in: self)

    addTeardownBlock { @MainActor in
      fixture.cleanUp()
      rig.cleanUp()
    }

    return rig
  }

  private func record(_ value: ScriptValue) throws -> [String: ScriptValue] {
    guard case .record(let fields) = value else {
      throw ScriptCallError.failed("expected a record, got \(value)")
    }

    return fields
  }

  private func settle(_ rig: FileOpenRig) async {
    for explorer in rig.explorers { await explorer.settle() }
  }

  private func folders(of explorer: FileExplorerApplet) throws -> [String] {
    try FileExplorerDescription.restore(explorer.describe()).folders
  }

  /// Catches an explorer's claim that takes folders from the terminal with no saved choice.
  func testAFolderOpensInATerminalUntilTheExplorerIsSaved() async throws {
    let rig = try makeRig()
    let (controller, source) = try rig.fixture.openWindow()
    let folder = try rig.subfolder("project")
    let anchor = RouteAnchor(controller: controller, pane: NodeID(rawValue: source.pane))

    await rig.opener.openNearest([folder], from: anchor)
    await rig.opener.open([folder], from: anchor)

    XCTAssertEqual(rig.record.made.map(\.typeID), ["terminal", "terminal"])
  }

  /// Catches a saved folder that splits the window while an explorer stands in it, or that lands in
  /// that explorer out of order.
  func testSavedFoldersOpenAsTabsInTheNearestExplorer() async throws {
    let rig = try makeRig()
    let (controller, source) = try rig.fixture.openWindow()
    let start = try rig.subfolder("a")
    let folders = [try rig.subfolder("b"), try rig.subfolder("c")]
    let (pane, explorer) = try rig.userExplorer(showing: start, in: controller, beside: source)
    let panes = controller.paneIDs.count

    rig.saveExplorerForFolders()
    await rig.opener.openNearest(
      folders, from: RouteAnchor(controller: controller, pane: NodeID(rawValue: source.pane)))
    await settle(rig)

    XCTAssertEqual(try self.folders(of: explorer), [start.path] + folders.map(\.path))
    XCTAssertEqual(explorer.currentDirectory, folders[1].path)
    XCTAssertEqual(controller.paneIDs.count, panes)
    XCTAssertEqual(controller.focusedPane, pane)
    XCTAssertEqual(rig.record.made.count, 0)
  }

  /// Catches a batch with no explorer to take it that makes a pane for each folder.
  func testWithNoExplorerABatchOfFoldersSharesOneNewPane() async throws {
    let rig = try makeRig()
    let (controller, source) = try rig.fixture.openWindow()
    let folders = [try rig.subfolder("b"), try rig.subfolder("c")]

    rig.saveExplorerForFolders()
    await rig.opener.openNearest(
      folders, from: RouteAnchor(controller: controller, pane: NodeID(rawValue: source.pane)))
    await settle(rig)

    let explorer = try XCTUnwrap(rig.explorers.first)

    XCTAssertEqual(controller.paneIDs.count, 2)
    XCTAssertEqual(rig.explorers.count, 1)
    XCTAssertEqual(try self.folders(of: explorer), folders.map(\.path))
    XCTAssertEqual(explorer.currentDirectory, folders[1].path)
  }

  /// Catches `uniterm open` adding to a pane the user made, or still opening a terminal once the
  /// explorer is saved.
  func testUnitermOpenMakesANewExplorerPane() async throws {
    let rig = try makeRig()
    let (controller, source) = try rig.fixture.openWindow()
    let start = try rig.subfolder("a")
    let folder = try rig.subfolder("b")
    let (_, explorer) = try rig.userExplorer(showing: start, in: controller, beside: source)
    let panes = controller.paneIDs.count

    rig.saveExplorerForFolders()
    await rig.opener.open(
      [folder], from: RouteAnchor(controller: controller, pane: NodeID(rawValue: source.pane)))
    await settle(rig)

    XCTAssertEqual(controller.paneIDs.count, panes + 1)
    XCTAssertEqual(rig.explorers.last?.currentDirectory, folder.path)
    XCTAssertEqual(explorer.publishedTabs.count, 1)
  }

  /// Catches a program's folder that reaches the explorer with no saved choice, by naming a pane.
  func testAProgramsFolderGoesToATerminalByDefault() async throws {
    let rig = try makeRig()
    let (_, source) = try rig.fixture.openWindow()
    let folder = try rig.subfolder("b")
    let (pane, explorer) = try await rig.ownedExplorer(
      showing: try rig.subfolder("a"), beside: source)

    do {
      _ = try await rig.open(
        folder,
        pane: rig.fixture.target(
          ScriptPaneReference(window: source.window, pane: pane.rawValue)))
      XCTFail("the explorer took a folder nothing saved it for")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .notFound, error.text)
    }

    let reply = try record(try await rig.open(folder))

    XCTAssertEqual(reply["new-pane"], .bool(true))
    XCTAssertEqual(rig.record.made.map(\.typeID), ["terminal"])
    XCTAssertEqual(explorer.publishedTabs.count, 1)
  }

  /// Catches a program's folder that gets no identity back, a tab the program does not own, and a
  /// tab of the group's owner that is not handed back with the ones `open-tab` made.
  func testAProgramsFolderOpensAsATabInTheExplorerItNames() async throws {
    let rig = try makeRig()
    let (_, source) = try rig.fixture.openWindow()
    let folder = try rig.subfolder("b")
    let (pane, explorer) = try await rig.ownedExplorer(
      showing: try rig.subfolder("a"), beside: source)

    rig.saveExplorerForFolders()
    let reply = try record(
      try await rig.open(
        folder,
        pane: rig.fixture.target(
          ScriptPaneReference(window: source.window, pane: pane.rawValue))))
    await settle(rig)

    let tab = try XCTUnwrap(rig.fixture.tab(of: reply["tab-id"]))

    XCTAssertEqual(reply["outcome"], .string("opened"))
    XCTAssertNil(reply["new-pane"])
    XCTAssertEqual(rig.fixture.pane(of: reply["pane-id"]), pane)
    XCTAssertEqual(explorer.publishedTabs.selected, tab)
    XCTAssertEqual(explorer.currentDirectory, folder.path)
    XCTAssertEqual(explorer.tabOwner(of: tab), WindowScripting.grant(of: rig.fixture.caller))
    XCTAssertEqual(explorer.markedTabTitles, ["a", "b"])
  }

  /// Catches a program's open that names no pane making an explorer pane, or falling back to a
  /// terminal against the user's choice.
  func testAProgramsFolderWithNoPaneNamedIsRefusedOnceTheExplorerIsSaved() async throws {
    let rig = try makeRig()
    let (controller, _) = try rig.fixture.openWindow()
    let folder = try rig.subfolder("b")

    rig.saveExplorerForFolders()

    do {
      _ = try await rig.open(folder)
      XCTFail("the folder opened")
    } catch let error as ScriptCallError {
      XCTAssertEqual(error.kind, .notFound, error.text)
    }

    XCTAssertEqual(controller.paneIDs.count, 1)
    XCTAssertEqual(rig.record.made.count, 0)
  }

  /// Catches a program told of a folder outside its read scope. The explorer lists by path after
  /// the scope check, so a folder swapped for a link in between is listed where the link leads.
  func testAFolderSwappedOutOfTheScopeBeforeItIsListedIsWithheld() async throws {
    let rig = try makeRig()
    let (controller, source) = try rig.fixture.openWindow()
    let folder = try rig.subfolder("b")

    rig.explorerLister = FolderLister(
      looking: LookupPool.fake(
        FakeLookups(list: { path, _, report in
          report(.opened(realPath: path == folder.path ? "/synthetic/outside" : path))
          return 0
        })))
    let (pane, _) = try await rig.ownedExplorer(showing: try rig.subfolder("a"), beside: source)

    rig.saveExplorerForFolders()
    _ = try await rig.open(
      folder,
      pane: rig.fixture.target(ScriptPaneReference(window: source.window, pane: pane.rawValue)))
    await settle(rig)

    let reply = try rig.fixture.scripting.listPanes(
      window: rig.fixture.windowIdentity(controller.scriptWindowID), caller: rig.fixture.caller,
      access: rig.access)

    guard case .array(let entries) = reply else { return XCTFail("\(reply)") }

    let fields = try XCTUnwrap(
      try entries.map { try record($0) }.first { rig.fixture.pane(of: $0["pane-id"]) == pane })

    XCTAssertEqual(fields["title"], .string(""))
    XCTAssertNil(fields["held-directory"])

    guard case .array(let tabs)? = fields["tabs"] else { return XCTFail("\(fields)") }

    XCTAssertEqual(try tabs.map { try record($0)["title"] }, [.string("a"), .string("")])
  }
}
