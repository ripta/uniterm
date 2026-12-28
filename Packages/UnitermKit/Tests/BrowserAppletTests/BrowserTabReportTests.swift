import AppKit
import AppletKit
import AppletTestSupport
import BrowserModel
import WebKit
import XCTest

@testable import BrowserApplet

/// What the browser tells its host about its tabs, in a pane of 10,000. Each test asserts the exact
/// change the host hears and that it is not the whole list. A replayer keeps its own copy of the
/// list from the reports alone, and after every report the copy equals the published list.
@MainActor
final class BrowserTabReportTests: XCTestCase {
  private var applet: BrowserApplet!
  private var host: RecordingHost!
  private var replayer: TabReportReplayer!
  private var problems: [String] = []

  override func setUpWithError() throws {
    applet = try BrowserTabBoundTests.restored(BrowserTabBoundTests.large)
    host = RecordingHost()
    applet.host = host
    replayer = TabReportReplayer(applet.publishedTabs)

    host.onTabChange = { [unowned self] applet, change in
      if let problem = replayer.replay(change, from: applet.publishedTabs) {
        problems.append(problem)
      }
    }
  }

  override func tearDown() async throws {
    applet.close()
  }

  private var reports: [AppletTabChange] { host.tabChangeValues }

  /// Catches a title change reported as more than its tab. One tab's entry changes and the host
  /// hears that tab's ID, with no insert, no remove, and no selection move.
  func testATitleChangeIsReportedByIDInALargePane() throws {
    let target = applet.tabs[5_000]

    _ = target.entry.update(title: "moved off the title", markers: AppletMarkerSet())
    applet.refresh(.changed(target.id))

    XCTAssertEqual(reports, [.changed(target.id)])
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches an open reported as the whole list, or at the wrong place. A tab opens right after the
  /// selected one, so the host hears the insert at that position and the selection move.
  func testAnOpenIsReportedAsOneInsertAtItsPosition() throws {
    applet.selectTab(at: 7)
    host.forgetReports()

    let opened = try XCTUnwrap(applet.openTab(startingIn: nil, for: nil))

    let report = try XCTUnwrap(reports.first)

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(report.inserted, [8..<9])
    XCTAssertEqual(applet.tabs[8].id, opened)
    XCTAssertTrue(report.selectionMoved)
    XCTAssertTrue(report.changed.isEmpty)
    XCTAssertTrue(report.removed.isEmpty)
    XCTAssertFalse(report.isWholeList)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a selection change that names a tab, or reports nothing. Only the selection moves.
  func testASelectionChangeIsReportedAsTheSelectionAlone() {
    applet.selectTab(at: 2_000)

    XCTAssertEqual(reports, [.selection])
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a close reported by position, or as the whole list. The host hears the closed tab's ID
  /// and nothing else, since the selected tab stays.
  func testACloseIsReportedByTheClosedTabsID() async throws {
    let closing = applet.tabs[7_000].id

    let result = await applet.closeTabs(ids: [closing])

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(reports, [.removed(closing)])
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a Close Other Tabs that reports a remove per tab, or only some of them. Closing 9,999
  /// tabs is one report that names every ID, so the window drops their identities in one pass.
  func testClosingManyTabsIsOneReportNamingEveryID() async throws {
    let selected = applet.tab.id
    let doomed = applet.tabs.map(\.id).filter { $0 != selected }

    let result = await applet.closeTabs(ids: doomed)

    XCTAssertEqual(result, .closed)
    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.removed, Set(doomed))
    XCTAssertEqual(reports.first?.inserted, [])
    XCTAssertEqual(applet.publishedTabs.count, 1)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a refresh that names no tab but reports one anyway, or recomputes a title. Nothing
  /// changed, so the host hears nothing, and no title is cleaned.
  func testARefreshThatNamesNoTabTouchesNoTabAndReportsNothing() {
    let cleaned = applet.titleCleanings

    applet.refresh(.none)
    applet.refresh(.none)

    XCTAssertTrue(reports.isEmpty)
    XCTAssertEqual(applet.titleCleanings, cleaned)
  }

  /// Catches the pane's authority change reported as a change to tabs it did not mark. A grant owns
  /// two tabs. Only their entries change, so the host hears those IDs.
  func testAnAuthorityChangeNamesOnlyTheTabsItMarked() throws {
    let owner = AppletCaller(grant: "connection 1")
    let owned = [applet.tabs[10].id, applet.tabs[9_990].id]

    applet.setOwners(owner, for: owned)
    applet.authorityDidChange(PaneAuthority(owners: [owner]))

    let report = try XCTUnwrap(reports.last)

    XCTAssertEqual(report.changed, Set(owned))
    XCTAssertFalse(report.isWholeList)
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }

  /// Catches a reopened tab reported at the wrong place. A tab goes back to its old index, and the
  /// host hears the insert there.
  func testAReopenedTabIsReportedAtItsOldIndex() async throws {
    let closing = applet.tabs[40].id

    _ = await applet.closeTabs(ids: [closing])

    let stamp = try XCTUnwrap(applet.closedTabStamps.first)

    host.forgetReports()

    _ = applet.reopenTab(stamp: stamp, startingIn: .none, select: false)

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first?.inserted, [40..<41])
    XCTAssertTrue(problems.isEmpty, "\(problems)")
  }
}
