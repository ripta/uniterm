import AppKit
import AppletKit
import AppletTestSupport
import BrowserModel
import BrowserTestSupport
import WebKit
import XCTest

@testable import BrowserApplet

/// What the pane's own tab work costs as the tab count grows, counted in operations. A change to
/// one tab cleans one title, a change that names no tab cleans none, and an open or a close reports
/// the tabs it touched. The tests cannot say how long a pass takes. The timing rows own that.
@MainActor
final class BrowserTabBoundTests: XCTestCase {
  static let large = 10_000

  static func restored(_ count: Int) throws -> BrowserApplet {
    let records = (0..<count).map {
      BrowserDescription.Tab(url: "https://example.test/\($0)", title: "Tab \($0)")
    }
    let description = try AppletDescription(
      type: BrowserDescription.typeID, version: BrowserDescription.currentVersion,
      payload: JSONValue(encoding: BrowserDescription(tabs: records, selected: 0)))

    return BrowserApplet(
      restored: try BrowserRestoreValue(description), dataStore: WKWebsiteDataStore.nonPersistent(),
      services: BrowserServices.testing())
  }

  /// A navigation action that names an address, for a test that opens a window the way a page does.
  final class FakeAction: WKNavigationAction {
    let target: URLRequest

    init(_ url: URL) {
      target = URLRequest(url: url)
      super.init()
    }

    override var request: URLRequest { target }
  }

  /// Catches a refresh that recomputes every tab's title for a change to one tab. The cleaning
  /// count moves by one for a named tab, by none for a change that names no tab or only the
  /// selection, and by the tab count for a change every tab may show.
  func testARefreshCleansOnlyTheTabsTheChangeNames() throws {
    let applet = try Self.restored(Self.large)
    defer { applet.close() }

    let initial = applet.titleCleanings

    XCTAssertEqual(initial, Self.large)

    applet.refresh(.changed(applet.tabs[5_000].id))
    XCTAssertEqual(applet.titleCleanings, initial + 1)

    let revision = applet.revision

    applet.refresh(.none)
    applet.refresh(.selection)
    XCTAssertEqual(applet.titleCleanings, initial + 1)
    XCTAssertEqual(applet.revision, revision, "a change that names no tab moved the revision")

    applet.refresh(.all)
    XCTAssertEqual(applet.titleCleanings, initial + 1 + Self.large)
  }

  /// Catches an open that republishes the tab list. The new tab is the only title cleaned, and the
  /// positions written are the tabs after it.
  func testAnOpenCleansTheNewTabAndRenumbersOnlyTheTabsAfterIt() throws {
    let applet = try Self.restored(Self.large)
    defer { applet.close() }

    applet.selectTab(at: Self.large - 5)

    let cleaned = applet.titleCleanings
    let written = applet.store.positionWrites

    applet.openTab()

    XCTAssertEqual(applet.tabs.count, Self.large + 1)
    XCTAssertEqual(applet.titleCleanings, cleaned + 1)
    XCTAssertEqual(applet.store.positionWrites - written, 5)
  }

  /// Catches a run of opens whose total work is quadratic. Each open follows the selected tab,
  /// which is the last, so each open cleans one title and writes one position. A thousand opens
  /// outrun the 120-second package-test limit in a debug build, so the run is 200.
  func testTwoHundredOpensDoLinearWork() throws {
    let applet = try Self.restored(1)
    defer { applet.close() }

    let cleaned = applet.titleCleanings
    let written = applet.store.positionWrites

    for _ in 0..<200 { applet.openTab() }

    XCTAssertEqual(applet.tabs.count, 201)
    XCTAssertEqual(applet.titleCleanings - cleaned, 200)
    XCTAssertEqual(applet.store.positionWrites - written, 200)
  }

  /// Catches a bulk close that costs a pass for each tab. Closing 9,999 of 10,000 tabs publishes
  /// nothing again, since the tab that stays keeps its entry, and the one splice renumbers it once.
  func testClosingManyTabsCleansNoTitleAndSplicesOnce() async throws {
    let applet = try Self.restored(Self.large)
    defer { applet.close() }

    let cleaned = applet.titleCleanings
    let doomed = applet.tabs[0..<(Self.large - 1)].map(\.id)
    let before = applet.store.positionWrites

    let result = await applet.closeTabs(ids: Array(doomed))

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(applet.tabs.count, 1)
    XCTAssertEqual(applet.titleCleanings, cleaned)
    XCTAssertEqual(applet.store.positionWrites - before, 1)
    XCTAssertTrue(applet.tabs.indices.allSatisfy { applet.tabs[$0].entry.position == $0 })
  }

  /// Catches a write the saved state misses. The revision moves at the write, so an open, a
  /// selection, and a close each move it without a declaration. The record setter moves it too,
  /// and the saved-state tests own that.
  func testTheRevisionMovesAtEachWrite() async throws {
    let applet = try Self.restored(10)
    defer { applet.close() }

    var seen = applet.revision

    applet.openTab()
    XCTAssertNotEqual(applet.revision, seen)
    seen = applet.revision

    applet.selectTab(at: 2)
    XCTAssertNotEqual(applet.revision, seen)
    seen = applet.revision

    _ = await applet.closeTabs(ids: [applet.tabs[4].id])
    XCTAssertNotEqual(applet.revision, seen)
  }

  /// Catches a close that selects the wrong neighbor, or one that loads a tab it is about to
  /// close. Closing the selected tab and its next neighbor selects the tab after both.
  func testClosingTheSelectedTabAndItsNeighborSelectsTheNextSurvivor() async throws {
    let applet = try Self.restored(6)
    defer { applet.close() }

    applet.selectTab(at: 2)

    let survivor = applet.tabs[4].id

    _ = await applet.closeTabs(ids: [applet.tabs[2].id, applet.tabs[3].id])

    XCTAssertEqual(applet.tab.id, survivor)
    XCTAssertEqual(applet.publishedTabs.selected, survivor)
    XCTAssertEqual(applet.selectedIndex, 2)
  }

  /// Catches an owner setter that skips the work the old table did. A tab with an owner is found by
  /// the owner's index, loses it when cleared, and a whole-table assignment changes only the tabs
  /// that differ.
  func testTheOwnerSetterKeepsTheIndexAndTheTableTogether() throws {
    let applet = try Self.restored(20)
    defer { applet.close() }

    let alice = AppletCaller(grant: "connection 1")
    let bob = AppletCaller(grant: "connection 2")
    let first = applet.tabs[3].id
    let second = applet.tabs[7].id

    applet.setOwner(alice, for: first)
    applet.setOwner(bob, for: second)

    XCTAssertEqual(Set(applet.ownedTabs(of: alice)), [first])
    XCTAssertEqual(applet.tabOwners, [first: alice, second: bob])

    applet.setOwner(nil, for: first)
    XCTAssertEqual(applet.ownedTabs(of: alice), [])

    applet.tabOwners = [first: bob]
    XCTAssertEqual(Set(applet.ownedTabs(of: bob)), [first])
    XCTAssertEqual(applet.tabOwners, [first: bob])
  }

  /// Catches a grant's end that walks the pane. The grant owns three of 10,000 tabs, and its end
  /// cleans those three titles and no others.
  func testAGrantEndTouchesOnlyThatControllersTabs() throws {
    let applet = try Self.restored(Self.large)
    defer { applet.close() }

    let alice = AppletCaller(grant: "connection 1")
    let bob = AppletCaller(grant: "connection 2")

    applet.setOwners(alice, for: [applet.tabs[10].id, applet.tabs[20].id, applet.tabs[30].id])
    applet.setOwner(bob, for: applet.tabs[40].id)

    let cleaned = applet.titleCleanings

    applet.grantDidEnd(alice)

    XCTAssertEqual(applet.titleCleanings - cleaned, 3)
    XCTAssertEqual(applet.ownedTabs(of: alice), [])
    XCTAssertEqual(applet.ownedTabs(of: bob), [applet.tabs[40].id])
  }

  /// Catches a download update that touches a tab. A progress report names no tab, so it cleans no
  /// title and moves no saved-state revision, whatever the tab count.
  func testADownloadUpdateAtALargeCountTouchesNoTabAndMovesNoRevision() throws {
    let applet = try Self.restored(Self.large)
    defer { applet.close() }

    let cleaned = applet.titleCleanings
    let revision = applet.revision
    let written = applet.store.positionWrites

    applet.downloadsDidChange(applet.downloads)

    XCTAssertEqual(applet.titleCleanings, cleaned)
    XCTAssertEqual(applet.revision, revision)
    XCTAssertEqual(applet.store.positionWrites, written)
  }

  /// Catches an equal title that reads as a change. Refreshing a tab whose title did not change
  /// leaves the revision alone and tells the host nothing about the tab list.
  func testAnEqualTitleMovesNoRevisionAndReportsNoTabChange() throws {
    let applet = try Self.restored(50)
    defer { applet.close() }

    let host = RecordingHost()

    applet.host = host
    applet.refresh(.changed(applet.tabs[7].id))

    let revision = applet.revision
    let reported = host.tabChanges

    applet.refresh(.changed(applet.tabs[7].id))
    applet.refresh(.changed(Set(applet.tabs[5..<10].map(\.id))))

    XCTAssertEqual(applet.revision, revision)
    XCTAssertEqual(host.tabChanges, reported)
  }

  /// Catches a snapshot that follows the applet after it was taken, and a read past the end that
  /// answers a tab. The copy stays as it was when the tabs change, and a position past the count
  /// answers nil.
  func testASnapshotIsUnchangedAfterTheTabsChangeAndAReadPastTheCountIsNil() async throws {
    let applet = try Self.restored(20)
    defer { applet.close() }

    let snapshot = applet.publishedTabs.snapshot()
    let titles = snapshot.all.map(\.title)

    applet.openTab()
    _ = await applet.closeTabs(ids: [applet.tabs[2].id, applet.tabs[3].id])

    XCTAssertEqual(snapshot.all.count, 20)
    XCTAssertEqual(snapshot.all.map(\.title), titles)
    XCTAssertEqual(applet.publishedTabs.count, 19)
    XCTAssertNil(applet.publishedTabs[19])
    XCTAssertNil(applet.publishedTabs[-1])
    XCTAssertNil(applet.publishedTabs.entry(at: 19))
  }

  /// Catches a script-group lookup that walks the pane. A page opens three tabs from a pane of 10,000
  /// tabs, and again from a pane of 20. The members read are the same, so the cost follows the
  /// group.
  func testTheScriptGroupEndIsBoundedByTheGroupSize() throws {
    var reads: [Int] = []

    for count in [20, Self.large] {
      let applet = try Self.restored(count)
      defer { applet.close() }

      let page = applet.tabs[5]
      let before = applet.scriptGroupReads

      for number in 0..<3 {
        _ = applet.tab(
          page, openWindowWith: WKWebViewConfiguration(),
          for: FakeAction(URL(string: "https://example.test/pop/\(number)")!), byUser: false,
          program: nil)
      }

      reads.append(applet.scriptGroupReads - before)
    }

    XCTAssertEqual(reads, [3, 3])
  }

  /// Catches a bar list that keeps a closed pane's applet alive. The list is held the way the bar
  /// holds it, and the applet goes when its owner lets it go.
  func testTheBarsListDoesNotKeepTheApplet() throws {
    var list: AppletTabList?
    weak var watched: BrowserApplet?

    try autoreleasepool {
      let applet = try Self.restored(3)

      watched = applet
      list = applet.publishedTabs
      applet.close()
    }

    XCTAssertNil(watched, "the tab list kept the applet alive")
    XCTAssertEqual(list?.count, 0)
  }
}
