import AppKit
import AppletKit
import DirectoryTestSupport
import LookupPool
import LookupTestSupport
import LookupWire
import XCTest

@testable import FileExplorerApplet

/// A folder the host routes to the explorer: the tab an open pane adds for it, and the pane made to
/// show it. The folders are fakes. Which pane the host picks is proven by `FolderRoutingTests`.
@MainActor
final class RoutedFolderTests: XCTestCase {
  private var panes: [ExplorerPane] = []

  override func tearDown() async throws {
    for pane in panes {
      pane.applet.close()
      pane.window.close()
    }
    panes = []
  }

  private func pane(_ folders: FakeFolders, info: FakeInfo? = nil) async
    -> ExplorerPane
  {
    let pane = ExplorerPane(
      "/s", lister: folders.lister(settingApplies: false, info: info))
    panes.append(pane)
    await pane.open()

    return pane
  }

  private func tree() -> FakeFolders {
    FakeFolders(["/s": [.file("here")], "/s/one": [.file("first")], "/s/two": [.file("second")]])
  }

  private func folder(_ path: String) -> URL {
    URL(fileURLWithPath: path, isDirectory: true)
  }

  /// Catches a routed folder that lands anywhere but after the selected tab, that stays unselected,
  /// leaves the keyboard behind, belongs to no one, or never reaches the saved layout.
  func testARoutedFolderBecomesATabAfterTheSelectedOne() async throws {
    let pane = await pane(tree())
    let first = pane.tab.id
    let last = try XCTUnwrap(pane.applet.openTab(startingIn: nil))
    XCTAssertTrue(pane.applet.selectTab(id: first))
    await pane.applet.settle()
    let saved = pane.applet.savedStateRevision
    let caller = AppletCaller(grant: "connection 1")

    let added = pane.applet.addTab(
      opening: folder("/s/one"), startDirectory: "/s/one", for: caller)
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.publishedTabs.all.map(\.id), [first, added, last])
    XCTAssertEqual(pane.applet.publishedTabs.selected, added)
    XCTAssertEqual(pane.applet.currentDirectory, "/s/one")
    XCTAssertEqual(pane.names, ["first"])
    XCTAssertTrue(pane.window.firstResponder === pane.table)
    XCTAssertEqual(pane.applet.tabOwner(of: added), caller)
    XCTAssertNil(pane.applet.tabOwner(of: first))
    XCTAssertEqual(
      try FileExplorerDescription.restore(pane.applet.describe()).folders, ["/s", "/s/one", "/s"])
    XCTAssertNotEqual(pane.applet.savedStateRevision, saved)
  }

  /// Catches a batch of routed folders that lands out of order, or selects another than the last.
  func testRoutedFoldersKeepTheirOrderAndTheLastIsSelected() async throws {
    let pane = await pane(tree())

    for add in pane.applet.addTabs(dropped: [folder("/s/one"), folder("/s/two")]) {
      await add.value
    }
    await pane.applet.settle()

    XCTAssertEqual(pane.titles, ["s", "one", "two"])
    XCTAssertEqual(pane.applet.currentDirectory, "/s/two")
    XCTAssertNil(pane.applet.tabOwner(of: pane.applet.publishedTabs.selected))
  }

  /// Catches a routed folder that is gone and opens home in its place, or shows an empty folder.
  func testARoutedFolderThatIsGoneSaysSo() async throws {
    let pane = await pane(tree(), info: fakeInfo(exists: { $0 != "/s/gone" }))

    pane.applet.addTab(opening: folder("/s/gone"), startDirectory: "/s/gone", for: nil)
    await pane.applet.settle()

    XCTAssertEqual(pane.applet.currentDirectory, "/s/gone")
    XCTAssertEqual(pane.tab.listing?.state, .failed(ENOENT))
    XCTAssertFalse(pane.view.message.isHidden)
    XCTAssertTrue(pane.view.message.stringValue.contains("/s/gone"))
  }

  /// Catches a pane made for a routed folder that shows home for a folder that is gone.
  func testAPaneMadeForARoutedFolderThatIsGoneSaysSo() async throws {
    let applet = FileExplorerApplet(
      showing: "/s/gone", home: testHome,
      lister: tree().lister(settingApplies: false, info: fakeInfo(exists: { $0 != "/s/gone" })))
    addTeardownBlock { @MainActor in applet.close() }

    applet.start(origin: .user)
    await applet.settle()

    XCTAssertEqual(applet.currentDirectory, "/s/gone")
    XCTAssertEqual(applet.tab.listing?.state, .failed(ENOENT))
  }

  /// Catches a pane that adds a tab after it closed, from an add still waiting its turn.
  func testClosingThePaneDropsAnAddThatWaits() async throws {
    let folders = tree()
    let pane = await pane(folders)

    let add = pane.applet.addTab(chosen: folder("/s/one"))
    pane.applet.close()
    await add.value

    XCTAssertEqual(pane.applet.publishedTabs.count, 1)
    XCTAssertFalse(folders.listed.contains("/s/one"))
  }
}
